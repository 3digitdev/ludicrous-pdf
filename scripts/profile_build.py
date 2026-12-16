"""Keep development compiler settings out of viewer performance comparisons."""
import plistlib

def require_release_app(root):
    path = root/'dist/Ludicrous PDF.app/Contents/Info.plist'
    if not path.exists():
        raise SystemExit('Build the app with ./scripts/build-macos.sh --release before profiling.')
    with path.open('rb') as handle:
        configuration = plistlib.load(handle).get('LudicrousBuildConfiguration', 'release')
    if configuration == 'debug':
        raise SystemExit('This is a development build. Run ./scripts/build-macos.sh --release before profiling performance.')
