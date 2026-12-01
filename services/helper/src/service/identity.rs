use std::path::Path;

use once_cell::sync::Lazy;

const STABLE_HELPER: &str = "FlClashXHelperService";
const PRE_HELPER: &str = "FlClashXPreHelperService";
/// The Windows build of this fork, FlClashX WMA, installs beside Pre.
const WMA_HELPER: &str = "FlClashXWMAHelperService";

/// A pre-release ships this binary as `FlClashXPreHelperService`, and every
/// name the Helper registers follows from that, so a stable and a pre-release
/// install keep their own service, port key, unit and socket.
static NAME: Lazy<&'static str> = Lazy::new(|| {
    std::env::current_exe()
        .map(|path| helper_name_of(&path))
        .unwrap_or(STABLE_HELPER)
});

static PRE: Lazy<bool> = Lazy::new(|| *NAME != STABLE_HELPER);

/// The name this binary registers under, from its own file name.
pub fn helper_name_of(executable: &Path) -> &'static str {
    let stem = executable.file_stem().and_then(|stem| stem.to_str());
    for name in [PRE_HELPER, WMA_HELPER] {
        if stem.is_some_and(|stem| stem.eq_ignore_ascii_case(name)) {
            return name;
        }
    }
    STABLE_HELPER
}

pub fn is_pre_helper(executable: &Path) -> bool {
    helper_name_of(executable) != STABLE_HELPER
}

pub fn helper_name() -> &'static str {
    *NAME
}

pub fn helper_name_for(pre: bool) -> &'static str {
    if pre {
        PRE_HELPER
    } else {
        STABLE_HELPER
    }
}

#[cfg(any(target_os = "linux", test))]
pub fn linux_service_for(pre: bool) -> &'static str {
    if pre {
        "flclashx-pre-helper"
    } else {
        "flclashx-helper"
    }
}

#[cfg(any(target_os = "linux", test))]
pub fn linux_runtime_dir_for(pre: bool) -> &'static str {
    if pre {
        "flclashx-pre"
    } else {
        "flclashx"
    }
}

#[cfg(target_os = "linux")]
pub fn is_pre() -> bool {
    *PRE
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_follow_the_helper_binary() {
        assert!(is_pre_helper(Path::new("FlClashXPreHelperService.exe")));
        assert!(is_pre_helper(Path::new(
            "/opt/FlClashXPre/FlClashXPreHelperService"
        )));
        assert!(!is_pre_helper(Path::new(
            "/opt/FlClashX/FlClashXHelperService"
        )));
        assert!(is_pre_helper(Path::new("FlClashXWMAHelperService.exe")));
        assert_eq!(
            helper_name_of(Path::new("/opt/FlClashXWMA/FlClashXWMAHelperService")),
            "FlClashXWMAHelperService"
        );
        assert_eq!(helper_name_for(true), "FlClashXPreHelperService");
        assert_eq!(helper_name_for(false), "FlClashXHelperService");
        assert_eq!(linux_service_for(true), "flclashx-pre-helper");
        assert_eq!(linux_runtime_dir_for(false), "flclashx");
    }
}
