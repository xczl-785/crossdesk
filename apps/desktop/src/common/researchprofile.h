#ifndef CROSSDESK_RESEARCH_PROFILE_H
#define CROSSDESK_RESEARCH_PROFILE_H

#ifndef CROSSDESK_RESEARCH_BUILD
#define CROSSDESK_RESEARCH_BUILD 0
#endif

#if CROSSDESK_RESEARCH_BUILD && !defined(CROSSDESK_RESEARCH_DATA_ROOT)
#error "Research builds require an absolute project-owned CROSSDESK_RESEARCH_DATA_ROOT"
#endif

#include <cstdlib>
#include <filesystem>
#include <string>

namespace crossdesk
{
inline const char* ProfileApplicationName()
{
#if CROSSDESK_RESEARCH_BUILD
    return "CrossDeskResearch";
#else
    return "CrossDesk";
#endif
}

inline constexpr unsigned ProfileDirectListenerPort()
{
#if CROSSDESK_RESEARCH_BUILD
    return 52889;
#else
    return 52888;
#endif
}

inline constexpr bool ProfileDirectListenerEnabledByDefault()
{
#if CROSSDESK_RESEARCH_BUILD
    return false;
#else
    return true;
#endif
}

#if CROSSDESK_RESEARCH_BUILD
inline std::filesystem::path ResearchPath(const char* component)
{
    return std::filesystem::path(CROSSDESK_RESEARCH_DATA_ROOT) / component;
}

inline bool EnsureResearchDirectory(const std::filesystem::path& directory,
    std::string& error)
{
    if (!directory.is_absolute())
    {
        error = "Research profile requires an absolute data directory";
        return false;
    }

    std::error_code code;
    std::filesystem::create_directories(directory, code);
    if (!code)
    {
        std::filesystem::permissions(directory, std::filesystem::perms::owner_all,
            std::filesystem::perm_options::replace, code);
    }
    if (code)
    {
        error = "Cannot prepare the private research profile directory: " + code.message();
        return false;
    }

    return true;
}

inline bool InitializeResearchProfile(std::string& error)
{
    for (const char* component : {"config", "cache", "logs", "tmp", "run"})
    {
        if (!EnsureResearchDirectory(ResearchPath(component), error))
        {
            return false;
        }
    }

    // This changes only the research process and children, never launchd/global
    // environment. Explicit temporary users also use ResearchPath("tmp").
    const auto temporary = ResearchPath("tmp").string() + "/";
    if (setenv("TMPDIR", temporary.c_str(), 1) != 0)
    {
        error = "Cannot configure the research process temporary directory";
        return false;
    }

    return true;
}
#endif
}

#endif
