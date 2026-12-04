namespace ComputerHost.WindowsAgent;

// Same handler used by HTTP and injected tests; authentication must precede
// capability checks and the nonce stays consumed on a definite refusal.
public static class WindowsPowerRequest
{
    public static IResult Handle(string action, HttpContext context, string id,
        bool enabled, PowerAuthentication? authentication, PowerDispatcher dispatcher)
    {
        if (!enabled || authentication is null) return Results.StatusCode(403);
        if (!AgentContract.SupportedPowerActions.Contains(action)) return Results.NotFound();
        if (context.Request.ContentLength is > 0 || context.Request.Headers.ContainsKey("Transfer-Encoding"))
            return Results.BadRequest(new { error = "body not allowed" });
        var remote = context.Connection.RemoteIpAddress?.ToString() ?? "unknown";
        var nonce = context.Request.Headers["X-ComputerHost-Nonce"].ToString();
        var signature = context.Request.Headers["X-ComputerHost-Signature"].ToString();
        if (!authentication.Authenticate(action, nonce, signature, remote)) return Results.Unauthorized();
        var dispatch = dispatcher.TrySchedule(action);
        if (dispatch == PowerDispatchResult.SuspendUnavailable)
            return Results.Conflict(new { error = "suspend unavailable" });
        if (dispatch == PowerDispatchResult.Busy)
            return Results.Conflict(new { error = "power operation already pending" });
        if (dispatch == PowerDispatchResult.ShutdownInProgress)
            return Results.Conflict(new { error = "Windows shutdown or reboot is already in progress" });
        if (dispatch != PowerDispatchResult.Accepted)
            return Results.StatusCode(503);
        context.Response.Headers["Cache-Control"] = "no-store";
        return Results.Json(AgentContract.PowerAccepted(id, action), statusCode: 202);
    }
}
