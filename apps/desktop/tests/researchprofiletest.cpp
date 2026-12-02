#include "common/researchprofile.h"
#include "path_manager.h"
#include "platform/autostart_backend.h"
#include "platform/instance_activation.h"
#include "platform/single_instance.h"

#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <string>
#include <unistd.h>

#define CHECK(expression) do \
{ \
    if (!(expression)) \
    { \
        std::fprintf(stderr, "Check failed at line %d: %s\n", __LINE__, #expression); \
        return 1; \
    } \
} while (false)

int main()
{
    crossdesk::PathManager paths("CrossDesk");
#if CROSSDESK_RESEARCH_BUILD
    std::string error;
    CHECK(crossdesk::InitializeResearchProfile(error));
    CHECK(paths.GetConfigPath() == crossdesk::ResearchPath("config"));
    CHECK(paths.GetCachePath() == crossdesk::ResearchPath("cache"));
    CHECK(paths.GetLogPath() == crossdesk::ResearchPath("logs"));
    CHECK(std::filesystem::path(std::getenv("TMPDIR")) ==
        crossdesk::ResearchPath("tmp") / "");
    CHECK(crossdesk::ProfileDirectListenerPort() == 52889);
    CHECK(!crossdesk::platform::EnableAutostart("CrossDesk", "/not-an-installed-app"));
    CHECK(!crossdesk::platform::IsAutostartEnabled("CrossDesk"));
    CHECK(crossdesk::platform::DisableAutostart("CrossDesk"));
    CHECK(crossdesk::platform::MigrateLegacyAutostart("CrossDesk"));

    crossdesk::platform::SingleInstanceGuard first;
    crossdesk::platform::SingleInstanceGuard second;
    using crossdesk::platform::InstanceResult;
    using crossdesk::platform::InstanceRole;
    CHECK(first.TryAcquire(InstanceRole::kClient, error) == InstanceResult::kAcquired);
    CHECK(second.TryAcquire(InstanceRole::kClient, error) == InstanceResult::kAlreadyRunning);
    const auto lockName = std::string("CrossDeskResearch-") +
        std::to_string(geteuid()) + "-client.lock";
    CHECK(std::filesystem::is_regular_file(crossdesk::ResearchPath("run") / lockName));
    crossdesk::platform::InstanceActivationReceiver activation;
    CHECK(activation.Start(error));
    CHECK(crossdesk::platform::RequestInstanceActivation(error));
    CHECK(activation.TakeRequest());
    CHECK(!activation.TakeRequest());
    std::puts("Research paths, instance leases, IPC and autostart isolation passed");
#else
    CHECK(std::string(crossdesk::ProfileApplicationName()) == "CrossDesk");
    CHECK(crossdesk::ProfileDirectListenerPort() == 52888);
    CHECK(paths.GetConfigPath().filename() == "CrossDesk");
    CHECK(paths.GetCachePath().filename() == "CrossDesk");
    CHECK(paths.GetLogPath().filename() == "CrossDesk");
    std::puts("Default profile path and port behavior preserved");
#endif

    return 0;
}
