// CI-only read-only SDK ABI check. Never invokes a power operation.
#include <windows.h>
#include <powrprof.h>
#include <cstddef>
#include <cstdio>

static_assert(sizeof(BOOLEAN) == 1, "BOOLEAN must be one byte");
static_assert(sizeof(SYSTEM_POWER_CAPABILITIES) == 76, "native output size changed");
static_assert(offsetof(SYSTEM_POWER_CAPABILITIES, SystemS3) == 5, "S3 offset changed");
static_assert(offsetof(SYSTEM_POWER_CAPABILITIES, AoAc) == 20, "AoAc offset changed");
static_assert(sizeof(void*) == 8, "qualify the published x64 ABI");

int main()
{
    SYSTEM_POWER_CAPABILITIES caps{};
    if (!GetPwrCapabilities(&caps)) {
        std::puts("FAIL native GetPwrCapabilities");
        return 1;
    }
    std::printf("PASS SDK ABI: size=%zu S3_offset=%zu AoAc_offset=%zu S3=%u AoAc=%u\n",
        sizeof(caps), offsetof(SYSTEM_POWER_CAPABILITIES, SystemS3),
        offsetof(SYSTEM_POWER_CAPABILITIES, AoAc),
        static_cast<unsigned>(caps.SystemS3 != 0),
        static_cast<unsigned>(caps.AoAc != 0));
    return 0;
}
