#import "MSSchema.h"

static NSDictionary *SW(NSString *key, NSString *label) { return @{@"type": @"switch", @"key": key, @"label": label}; }
static NSDictionary *SWR(NSString *key, NSString *label) { return @{@"type": @"switch", @"key": key, @"label": label, @"restart": @YES}; }
static NSDictionary *LIST(NSString *key, NSString *label, NSArray *values, NSArray *titles, BOOL restart) {
    return @{@"type": @"list", @"key": key, @"label": label, @"values": values, @"titles": titles, @"restart": @(restart)};
}
static NSDictionary *SLIDER(NSString *key, NSString *label, double min, double max, NSString *unit) {
    return @{@"type": @"slider", @"key": key, @"label": label, @"min": @(min), @"max": @(max), @"unit": unit ?: @""};
}
static NSDictionary *TEXT(NSString *key, NSString *label, NSString *placeholder, BOOL restart) {
    return @{@"type": @"text", @"key": key, @"label": label, @"placeholder": placeholder ?: @"", @"restart": @(restart)};
}
static NSDictionary *BUTTON(NSString *action, NSString *label, BOOL destructive) {
    return @{@"type": @"button", @"action": action, @"label": label, @"destructive": @(destructive)};
}
static NSDictionary *GROUP(NSString *title, NSString *footer, NSArray *items) {
    return @{@"title": title ?: @"", @"footer": footer ?: @"", @"items": items};
}

NSArray<NSArray<NSString *> *> *MSSchemaThemes(void) {
    return @[
        @[@"default", @"Apple", @"#FA2D48", @"#1C1C1E", @"#2C2C2E"],
        @[@"dynamic", @"Dynamic", @"#BF5AF2", @"#2A1B3D", @"#0A84FF"],
        @[@"oled", @"OLED", @"#FF375F", @"#000000", @"#0D0D0D"],
        @[@"midnight", @"Midnight", @"#7B93FF", @"#0B1026", @"#161D3D"],
        @[@"lavender", @"Lavender", @"#B79CFF", @"#17132A", @"#231C3D"],
        @[@"crimson", @"Crimson", @"#FF3B4E", @"#140608", @"#240C10"],
        @[@"bloodmoon", @"Blood Moon", @"#FF5E3A", @"#0E0507", @"#1E0B0E"],
        @[@"sunset", @"Sunset", @"#FF7A45", @"#1C0F16", @"#2B1820"],
        @[@"coffee", @"Coffee", @"#D4A373", @"#1C140F", @"#2A1F17"],
        @[@"forest", @"Forest", @"#4CC38A", @"#0F1A14", @"#18281F"],
        @[@"matcha", @"Matcha", @"#8DB255", @"#141A10", @"#1F2818"],
        @[@"vaporwave", @"Vaporwave", @"#00E5FF", @"#1B0B2E", @"#2C1248"],
        @[@"cyber", @"Cyber", @"#FCEE0A", @"#0C0C10", @"#18181F"],
        @[@"mono", @"Mono", @"#FFFFFF", @"#0A0A0A", @"#1A1A1A"],
        @[@"sakura", @"Sakura", @"#E0568A", @"#FFF5F7", @"#FFE3EA"],
        @[@"bubblegum", @"Bubblegum", @"#FF5FA2", @"#FFF0F7", @"#FFDCEB"],
        @[@"rosegold", @"Rose Gold", @"#C9787E", @"#FFF4F1", @"#F7E1DC"],
        @[@"mint", @"Mint", @"#2EC4A0", @"#F1FBF8", @"#DDF4EE"],
        @[@"ocean", @"Ocean", @"#0A84FF", @"#EEF6FF", @"#DCEBFF"],
        @[@"ice", @"Ice", @"#5AC8FA", @"#F2FAFF", @"#E0F1FB"],
        @[@"custom", @"Custom", @"#FF375F", @"#000000", @"#111111"],
    ];
}

NSArray<NSDictionary *> *MSSchemaPages(void) {
    static NSArray *pages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pages = @[
            @{@"name": @"Appearance", @"title": @"Appearance", @"icon": @"paintbrush.fill", @"color": @"#FF375F",
              @"subtitle": @"Themes, colors, fonts", @"groups": @[
                GROUP(@"Theme", @"Dynamic tints the whole app with the current album cover. Override fixes rows that other OLED / dark-mode tweaks turn pure black.", @[
                    @{@"type": @"themes", @"key": @"theme", @"label": @"Theme", @"restart": @YES},
                    SW(@"overrideOtherTweaks", @"Override other dark-mode tweaks"),
                    SW(@"adaptiveAccent", @"Accent follows the artwork"),
                ]),
                GROUP(@"Background", @"Shows behind Library, lists and sheets. Dim keeps text readable.", @[
                    LIST(@"backdrop", @"Background", @[@"none", @"gradient", @"artwork"], @[@"Theme color", @"Gradient", @"Blurred artwork"], YES),
                    LIST(@"gradientPreset", @"Gradient", @[@"aurora", @"dusk", @"ember", @"neon", @"peach", @"lagoon", @"candy", @"forest", @"midnight", @"sunrise", @"mono", @"theme", @"custom"],
                         @[@"Aurora", @"Dusk", @"Ember", @"Neon", @"Peach", @"Lagoon", @"Candy", @"Forest", @"Midnight", @"Sunrise", @"Mono", @"From theme", @"Custom"], YES),
                    LIST(@"gradientDirection", @"Direction", @[@"diagonal", @"vertical", @"horizontal"], @[@"Diagonal", @"Top to bottom", @"Left to right"], YES),
                    SLIDER(@"backdropDim", @"Dim", 0, 80, @"%"),
                ]),
                GROUP(@"Custom Colors", @"Hex values like #FF375F, used by the Custom theme.", @[
                    TEXT(@"customAccent", @"Accent", @"#FF375F", YES),
                    TEXT(@"customBackground", @"Background", @"#000000", YES),
                    TEXT(@"customSecondary", @"Cards / bars", @"#111111", YES),
                    TEXT(@"customText", @"Text", @"#FFFFFF", YES),
                    SWR(@"customIsDark", @"Dark appearance"),
                ]),
                GROUP(@"Custom Gradient", @"Used when Gradient is Custom. Leave Color 3 empty for two colors.", @[
                    TEXT(@"gradientColor1", @"Color 1", @"#1A1A40", YES),
                    TEXT(@"gradientColor2", @"Color 2", @"#7A0BC0", YES),
                    TEXT(@"gradientColor3", @"Color 3", @"None", YES),
                ]),
                GROUP(@"Fonts & Shapes", @"Artwork corners are a percentage of the artwork size: 0 keeps Apple's, 50 makes covers round.", @[
                    LIST(@"fontDesign", @"Font", @[@"default", @"rounded", @"serif", @"mono"], @[@"System", @"Rounded", @"Serif", @"Monospaced"], YES),
                    SWR(@"boldTitles", @"Heavy large titles"),
                    SWR(@"hideSeparators", @"Hide separator lines"),
                    SWR(@"clearNavBar", @"See-through top bar (no frosting)"),
                    SLIDER(@"artworkRadius", @"Artwork corners", 0, 50, @"%"),
                ]),
            ]},
            @{@"name": @"Layout", @"title": @"Tab Bar & Layout", @"icon": @"capsule.fill", @"color": @"#0A84FF",
              @"subtitle": @"Glass pill, tabs, declutter", @"groups": @[
                GROUP(@"Glass Tab Bar", @"A floating glass capsule like iOS 26, the same distance from the bottom and side of the screen. Circle: the song playing becomes a round cover next to it; tap it for Now Playing.", @[
                    SWR(@"pillTabBar", @"Floating glass tab bar"),
                    SW(@"pillSelection", @"Sliding selection highlight"),
                    LIST(@"miniPlayerStyle", @"Mini player", @[@"circle", @"card", @"default"], @[@"Circle with cover", @"Glass card", @"Apple default"], NO),
                    SWR(@"iconOnlyTabs", @"Icons only (no labels)"),
                ]),
                GROUP(@"Glass Look", @"Applies to the tab bar, the Now Playing circle, the mini player card and the Now Playing buttons. Solid uses your theme's card color; tint blends it into the blur.", @[
                    LIST(@"glassLook", @"Style", @[@"liquid", @"frosted", @"solid"], @[@"Liquid (shine)", @"Frosted", @"Solid (theme)"], NO),
                    SW(@"glassThemeTint", @"Tint with theme colors"),
                ]),
                GROUP(@"Tabs", @"Library always stays. With the tab bar hidden, Search moves to the Library header and the other tabs to its … menu.", @[
                    SWR(@"hideTabBar", @"Hide tab bar completely"),
                    SW(@"hideListenNow", @"Hide Listen Now"),
                    SW(@"hideBrowse", @"Hide Browse"),
                    SW(@"hideRadio", @"Hide Radio"),
                    SW(@"hideSearch", @"Hide Search"),
                    LIST(@"startTab", @"Open Music on", @[@"default", @"listennow", @"browse", @"radio", @"library", @"search"],
                         @[@"Last used", @"Listen Now", @"Browse", @"Radio", @"Library", @"Search"], NO),
                ]),
                GROUP(@"Library", @"Album grids applies to every album grid (Albums, artist pages…). Recently Added can have its own count.", @[
                    LIST(@"gridColumns", @"Album grids", @[@"default", @"3", @"4"], @[@"2 columns", @"3 columns", @"4 columns"], YES),
                    LIST(@"recentlyAddedColumns", @"Recently Added", @[@"default", @"2", @"3", @"4", @"5"], @[@"Same as album grids", @"2 columns", @"3 columns", @"4 columns", @"5 columns"], YES),
                    SW(@"hideRecentlyAdded", @"Hide Recently Added"),
                    SW(@"hideAccountButton", @"Hide account button"),
                ]),
                GROUP(@"Declutter", @"Button hiding matches English labels.", @[
                    SW(@"hideUpsells", @"Hide subscription banners"),
                    SW(@"hideExplicit", @"Hide explicit badges"),
                    SW(@"hideAirPlay", @"Hide AirPlay button"),
                    SW(@"hideLyricsButton", @"Hide lyrics button"),
                    SW(@"hideQueueButton", @"Hide queue button"),
                ]),
            ]},
            @{@"name": @"NowPlaying", @"title": @"Now Playing", @"icon": @"play.circle.fill", @"color": @"#FF2D55",
              @"subtitle": @"Glass player, sleep timer, gestures", @"groups": @[
                GROUP(@"Glass Player", @"An aurora of the cover's colors slowly moves behind the player, and MusicStuff's buttons sit in a glass capsule at the top.", @[
                    SW(@"npGlass", @"Glass Now Playing"),
                    SW(@"npAnimatedBackground", @"Animated background"),
                    LIST(@"npCoverShape", @"Cover shape", @[@"default", @"rounded", @"square", @"circle"], @[@"Apple default", @"Rounded", @"Square", @"Circle"], NO),
                    SW(@"hideVolumeSlider", @"Hide volume slider"),
                ]),
                GROUP(@"Extras", @"Moon: sleep timer. Speed: playback speed and EQ. Long-press the artwork to copy \"Title — Artist (Album)\".", @[
                    SW(@"sleepTimer", @"Sleep timer button"),
                    SW(@"speedButton", @"Speed & EQ button"),
                    SW(@"showAudioInfo", @"Codec & bitrate"),
                    SW(@"copyInfoGesture", @"Long-press artwork to copy info"),
                ]),
                GROUP(@"Gestures & Haptics", @"Drag the artwork sideways to change songs. Swipe the mini player to skip; long-press it for quick actions.", @[
                    SW(@"swipeArtwork", @"Drag artwork to skip"),
                    SW(@"doubleTapLike", @"Double-tap artwork to Love"),
                    SW(@"miniPlayerGestures", @"Mini player gestures"),
                    SW(@"haptics", @"Haptic feedback"),
                ]),
            ]},
            @{@"name": @"Playback", @"title": @"Playback", @"icon": @"forward.fill", @"color": @"#FF9F0A",
              @"subtitle": @"Seeking, shuffle & repeat", @"groups": @[
                GROUP(@"Seeking", @"Hold the next or previous button in Now Playing to jump.", @[
                    SW(@"seekLongPress", @"Hold skip buttons to seek"),
                    LIST(@"seekInterval", @"Seek distance", @[@5, @10, @15, @30, @60], @[@"5 seconds", @"10 seconds", @"15 seconds", @"30 seconds", @"1 minute"], NO),
                ]),
                GROUP(@"Modes", @"Restores shuffle and repeat the next time Music opens.", @[
                    SW(@"rememberModes", @"Remember shuffle & repeat"),
                ]),
            ]},
            @{@"name": @"Lyrics", @"title": @"Lyrics", @"icon": @"quote.bubble.fill", @"color": @"#BF5AF2",
              @"subtitle": @"Stored + synced lyrics", @"groups": @[
                GROUP(@"Lyrics", @"The lyrics button shows lyrics stored in the song file. Timestamped (LRC) lyrics scroll with the song; tap a line to jump.", @[
                    SW(@"lyricsEnabled", @"Show stored lyrics"),
                    LIST(@"lyricsSize", @"Text size", @[@"small", @"medium", @"large"], @[@"Small", @"Medium", @"Large"], NO),
                    SW(@"lyricsKeepAwake", @"Keep screen on while open"),
                ]),
                GROUP(@"Online", @"When a song has no stored lyrics, look it up on LRCLIB (lrclib.net), a free, open lyrics database. Only the title, artist and album are sent.", @[
                    SW(@"lyricsOnline", @"Find lyrics online (LRCLIB)"),
                ]),
            ]},
            @{@"name": @"UpNext", @"title": @"Up Next", @"icon": @"forward.end.fill", @"color": @"#FF375F",
              @"subtitle": @"Next song in the player (NextUp 3)", @"groups": @[
                GROUP(@"Up Next", @"Adds the next song under the player. Swipe it left to skip that song, right to bring back the one before. Built in from NextUp 3 by Yves (GPL-3.0).", @[
                    SW(@"nuEnabled", @"Show Up Next"),
                ]),
                GROUP(@"Where", nil, @[
                    SW(@"nuLockScreen", @"Lock Screen"),
                    SW(@"nuControlCenter", @"Control Center"),
                    SW(@"nuDynamicIsland", @"Dynamic Island"),
                ]),
                GROUP(@"Apps", nil, @[
                    SW(@"nuMusic", @"Apple Music"),
                    SW(@"nuPodcasts", @"Podcasts"),
                    SW(@"nuSpotify", @"Spotify"),
                    SW(@"nuYouTube", @"YouTube"),
                    SW(@"nuYouTubeMusic", @"YouTube Music"),
                    SW(@"nuSoundCloud", @"SoundCloud"),
                ]),
            ]},
            @{@"name": @"LockScreen", @"title": @"Lock Screen", @"icon": @"lock.fill", @"color": @"#5E5CE6",
              @"subtitle": @"Glass widget, drag to skip", @"groups": @[
                GROUP(@"Glass Player", @"Tints the lock screen player with the album colors and gives it a glass rim.", @[
                    SW(@"lsGlassPlayer", @"Glass lock screen player"),
                ]),
                GROUP(@"Lyrics", @"Shows the current line of synced lyrics on the lock screen while Music plays. Pick the text size and how high it sits. Needs lyrics with timestamps (stored in the song, or found on LRCLIB).", @[
                    SW(@"lsLyrics", @"Show synced lyrics"),
                    LIST(@"lsLyricsSize", @"Text size", @[@16, @18, @20, @22, @24, @28],
                         @[@"Small", @"Medium small", @"Medium", @"Medium large", @"Large", @"Extra large"], NO),
                    LIST(@"lsLyricsPosition", @"Height", @[@0, @12, @25, @40, @60, @100],
                         @[@"Just above the buttons", @"A little higher", @"Higher", @"Lower third", @"Upper half", @"Middle of the screen"], NO),
                ]),
                GROUP(@"Widget", @"Compact is one row: artwork, song, and play / pause and next right next to it; the card gets shorter. Big is the full player, with the volume slider in its own row under the buttons; the card gets taller. Transparent background leaves only the artwork, text and buttons on your wallpaper. Drag the song name left for the next song or right to go back: it follows your finger.", @[
                    LIST(@"lsLayout", @"Layout", @[@"standard", @"compact", @"big"], @[@"Standard", @"Compact", @"Big"], NO),
                    SW(@"lsTransparent", @"Transparent background"),
                    SW(@"lsSwipeTitle", @"Drag song name to skip"),
                    SW(@"lsNoBigArt", @"Don't open big artwork on tap"),
                ]),
                GROUP(@"Hide", @"Hiding the progress bar or the controls removes that whole row (the progress bar takes the times with it) and the card gets shorter, so there's no empty space. The volume slider has no room of its own on the lock screen card: shown, it sits on top of the buttons, so it's hidden by default. Headphones / output is the button at the right end of the buttons; AirPlay hides that one and the one next to the song name.", @[
                    SW(@"lsHideControls", @"Hide controls"),
                    SW(@"lsHideTimes", @"Hide times"),
                    SW(@"lsHideProgress", @"Hide progress bar"),
                    SW(@"lsHideViz", @"Hide visualizer"),
                    SW(@"lsHideHeadphones", @"Hide headphones / output button"),
                    SW(@"lsHideAirPlay", @"Hide AirPlay button"),
                    SW(@"lsHidePrev", @"Hide previous button"),
                    SW(@"lsHideNext", @"Hide next button"),
                    SW(@"lsHideVolume", @"Hide volume slider"),
                    SW(@"lsHideRouteLabel", @"Hide device / source line"),
                ]),
                GROUP(@"Artwork Background", @"While music plays, the lock screen background becomes the album cover. Blur 0 is sharp; around 10 is a light blur.", @[
                    SW(@"lsArtworkBackground", @"Album art as background"),
                    LIST(@"lsArtworkStyle", @"Style", @[@"blur", @"sharp"], @[@"Blurred", @"Sharp"], NO),
                    SLIDER(@"lsArtworkBlurAmount", @"Blur", 0, 30, nil),
                    SLIDER(@"lsArtworkDim", @"Dim", 0, 80, @"%"),
                ]),
            ]},
            @{@"name": @"Library", @"title": @"Library & Import", @"icon": @"square.and.arrow.down.fill", @"color": @"#30D158",
              @"subtitle": @"Import, tools, stats", @"groups": @[
                GROUP(@"Import", @"Adds an import button to Library (MP3, M4A, AAC, WAV, AIFF). You can also share audio files to MusicStuff Importer.", @[
                    SW(@"importButton", @"Import button in Library"),
                ]),
                GROUP(@"Library Tools", @"In the … menu in Library. Smart Shuffle builds a new queue from your whole library.", @[
                    SW(@"editSongInfo", @"Edit Song Info"),
                    SW(@"smartShuffle", @"Smart Shuffle"),
                ]),
                GROUP(@"Listening Stats", @"Records what you play in Music (30 s minimum), on this device only.", @[
                    SW(@"statsEnabled", @"Record listening stats"),
                ]),
            ]},
            @{@"name": @"LastFM", @"title": @"Last.fm", @"icon": @"dot.radiowaves.up.forward", @"color": @"#D51007",
              @"subtitle": @"Scrobbling", @"groups": @[
                GROUP(@"Scrobbling", @"A song counts after half of it (or 4 minutes) has played. Offline plays are sent later.", @[
                    SW(@"lastfmEnabled", @"Scrobble to Last.fm"),
                    SW(@"lastfmNowPlaying", @"Show \"Now Playing\" on Last.fm"),
                ]),
                GROUP(@"API Account", @"Create a free API account at last.fm/api/account/create (any app name) and paste its key and shared secret.", @[
                    TEXT(@"lastfmApiKey", @"API key", @"Paste key", NO),
                    @{@"type": @"secure", @"key": @"lastfmSecret", @"label": @"Shared secret", @"placeholder": @"Paste"},
                ]),
                GROUP(@"Account", @"You sign in on Last.fm's own page; MusicStuff never sees your password.", @[
                    BUTTON(@"lastfmConnect", @"Connect Last.fm…", NO),
                    BUTTON(@"lastfmDisconnect", @"Disconnect", YES),
                ]),
            ]},
            @{@"name": @"Reachability", @"title": @"Reachability Player", @"icon": @"arrow.down.to.line.compact", @"color": @"#FF9F0A",
              @"subtitle": @"Player in the Reachability space", @"groups": @[
                GROUP(@"Player", @"Swipe down on the bottom edge of the screen (Reachability) and the song that's playing shows in the space at the top, with artwork and controls. Reachability has to be on in Settings → Accessibility → Touch.", @[
                    SW(@"reachPlayer", @"Music player in Reachability"),
                    LIST(@"reachLayout", @"Layout", @[@"side", @"center"], @[@"Side by side", @"Centered"], NO),
                    LIST(@"reachBackground", @"Background", @[@"artwork", @"wallpaper"], @[@"Blurred artwork", @"Wallpaper"], NO),
                    LIST(@"reachArtSize", @"Artwork size", @[@60, @80, @100, @120, @140, @160, @180, @200, @220], @[@"60 pt", @"80 pt", @"100 pt", @"120 pt", @"140 pt", @"160 pt", @"180 pt", @"200 pt", @"220 pt"], NO),
                    LIST(@"reachFontScale", @"Text size", @[@70, @80, @90, @100, @110, @120, @130, @140, @150], @[@"70%", @"80%", @"90%", @"100%", @"110%", @"120%", @"130%", @"140%", @"150%"], NO),
                    SW(@"reachHideAlbum", @"Hide album"),
                    SW(@"reachHideArrow", @"Hide the arrow"),
                ]),
                GROUP(@"Reachability", @"Height is how far the screen moves down (the player always sits in the middle of the space). Artwork size is a share of that space. Stay open is how long Reachability waits before closing by itself.", @[
                    LIST(@"reachHeight", @"Height", @[@0, @25, @30, @35, @40, @45, @50, @55, @60, @65, @70, @75], @[@"System", @"25%", @"30%", @"35%", @"40%", @"45%", @"50%", @"55%", @"60%", @"65%", @"70%", @"75%"], NO),
                    LIST(@"reachKeepOpen", @"Stay open", @[@0, @5, @10, @15, @30, @60], @[@"System", @"5 s", @"10 s", @"15 s", @"30 s", @"1 min"], NO),
                ]),
            ]},
            @{@"name": @"Discord", @"title": @"Discord", @"icon": @"headphones", @"color": @"#5865F2",
              @"subtitle": @"Rich Presence", @"groups": @[
                GROUP(@"Rich Presence", @"iPresence by kainograze, built in: shows what you play in Music on your Discord profile, with Apple Music's icon. Clears when you pause and signs off after 5 minutes of nothing playing. Setting a status this way is against Discord's terms (same as iPresence), so there's a small risk to the account.", @[
                    SW(@"discordEnabled", @"Show as Discord status"),
                ]),
                GROUP(@"Album Art", @"The cover comes straight from your phone and is uploaded to your own Discord app, so it's always the right one. Make an app at discord.com/developers/applications (any name), then copy its Application ID from General Information and paste it here. A new cover can take a minute to show up the first time; the Music icon shows until then.", @[
                    SW(@"discordArtwork", @"Show album art"),
                    @{@"type": @"text", @"key": @"discordAppId", @"label": @"Application ID", @"placeholder": @"Paste ID", @"keyboard": @"numbers"},
                ]),
                GROUP(@"Account", @"Log in with Discord opens Discord's own website: you sign in there (your password only goes to Discord). The sign-in stays on this phone and is only sent to Discord.", @[
                    BUTTON(@"discordLogin", @"Log in with Discord…", NO),
                    BUTTON(@"discordLogout", @"Log out", YES),
                ]),
            ]},
        ];
    });
    return pages;
}

NSDictionary *MSSchemaItemForKey(NSString *key) {
    for (NSDictionary *p in MSSchemaPages())
        for (NSDictionary *g in p[@"groups"])
            for (NSDictionary *i in g[@"items"])
                if ([i[@"key"] isEqualToString:key]) return i;
    return nil;
}
