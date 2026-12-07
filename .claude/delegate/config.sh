# Settings for /delegate (sourced by the shared runner on this Mac; Codex never reads this file).
CHECK_CMD="scripts/check.sh"
SIGNOFF_CMDS=("scripts/check-private.sh --all" "scripts/check.sh")   # private-text scan over everything, then all checks (incl. text recognition and the app)
LOG_DIR="evidence/delegation"
# Keep Swift's build caches inside this folder, so the sandbox needs no outside write access.
export CLANG_MODULE_CACHE_PATH="$ROOT/build/codex-cache/clang"
export XDG_CACHE_HOME="$ROOT/build/codex-cache"
# SwiftPM/Xcode try to start their own sandbox inside Codex's, which macOS refuses; Codex's sandbox already applies.
export SPEEDATE_SWIFTPM_FLAGS="--disable-sandbox --manifest-cache local --cache-path $ROOT/build/codex-cache/swiftpm"
export SPEEDATE_XCODEBUILD_FLAGS="-IDEPackageSupportDisableManifestSandbox=YES -IDEPackageSupportDisablePluginExecutionSandbox=YES -packageCachePath $ROOT/build/codex-cache/xcode-packages"
# The app self-check opens Speedate's windows for ~30 s: due when app code changed, and before a push; ask the owner first.
APP_CHECK_CMD="scripts/check.sh --app-only"
APP_CHECK_PATHS="^(Speedate/|Speedate\.xcodeproj/|Config/)"
