# NextUp 3 (built into MusicStuff)

Source: https://github.com/Yves000/NextUp3 by Yves — GPL-3.0 (see LICENSE here).
Upstream commit: see UPSTREAM_COMMIT.

MusicStuff builds this as MusicStuffNextUp.dylib. Changes from upstream:
- hooks/NUHooksTCC.x: the `%hookf` on CFBundleGetValueForInfoDictionaryKey is hooked by hand with
  MSHookFunction (looked up at runtime), because build.py runs Logos with the runtime-only
  `internal` generator (no Substrate link).
- NUShared.h: also tries /var/jb/usr/lib/libsandy.dylib (rootless path).
- No preference pane: settings live in MusicStuff (Up Next page). SpringBoard publishes them
  into NextUp's notify-state word (MSPublishNextUp in SpringBoard/SpringBoard.m).

Logos itself (tools/logos) is from https://github.com/theos/logos (see its LICENSE.md).
Because this code is GPL-3.0, a MusicStuff package that includes it is GPL-3.0 when shared.
