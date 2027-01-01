/**
 * @file HermesAppDelegate.m
 * @brief Implementation of the AppDelegate for Hermes
 *
 * Contains startup routines, and other interfaces with the OS
 */

#import <SPMediaKeyTap/SPMediaKeyTap.h>
#import <MediaPlayer/MediaPlayer.h>

#import "AuthController.h"
#import "LyricsController.h"
#import "HistoryController.h"
#import "Integration/Keychain.h"
#import "PlaybackController.h"
#import "PreferencesController.h"
#import "StationController.h"
#import "StationsController.h"
#import "Notifications.h"
#import "URLConnection.h"
#import "Views/HermesMainWindow.h"

// strftime_l()
#include <xlocale.h>

#define HERMES_LOG_DIRECTORY_PATH @"~/Library/Logs/Hermes/"
#define DEBUG_MODE_TITLE_PREFIX @"🐞 "
#define STATUS_BAR_MAX_WIDTH 200

@interface HermesAppDelegate ()

@property (readonly) NSString *hermesLogFile;
@property (readonly, nonatomic) FILE *hermesLogFileHandle;

@end

@implementation HermesAppDelegate

@synthesize stations, auth, playback, pandora, window, history, station,
            notifier, scrobbler, networkManager, preferences, lyrics;

- (id) init {
  if ((self = [super init])) {
    pandora = [[Pandora alloc] init];
    _debugMode = NO;
  }
  return self;
}

- (void)dealloc {
  if (self.hermesLogFileHandle) {
    fclose(self.hermesLogFileHandle);
  }
}

#pragma mark - NSApplicationDelegate

- (BOOL) applicationShouldHandleReopen:(NSApplication *)theApplication
                    hasVisibleWindows:(BOOL)flag {
  if (!flag) {
    [window makeKeyAndOrderFront:nil];
  }

  return YES;
}

- (NSMenu *)applicationDockMenu:(NSApplication *)sender {
  NSMenu *menu = [[NSMenu alloc] init];
  NSMenuItem *menuItem;
  Song *song = [[playback playing] playingSong];
  if (song != nil) {
    [menu addItemWithTitle:nowPlaying.title action:nil keyEquivalent:@""];
    [menu addItemWithTitle:[@"   " stringByAppendingString:song.title] action:nil keyEquivalent:@""];
    [menu addItemWithTitle:[@"   " stringByAppendingString:song.artist] action:nil keyEquivalent:@""];
    [menu addItem:[NSMenuItem separatorItem]];
  }
  NSString *title;
  if ([[playback playing] isPaused] || song == nil) {
    title = @"Play";
  } else {
    title = @"Pause";
  }
  menuItem = [menu addItemWithTitle:title
                             action:@selector(playpause:)
                      keyEquivalent:@""];
  [menuItem setTarget:playback];
  menuItem = [menu addItemWithTitle:@"Like"
                             action:@selector(like:)
                      keyEquivalent:@""];
  [menuItem setTarget:playback];
  if ([[song nrating] intValue] == 1) {
    menuItem.state = NSControlStateValueOn;
  }
  menuItem = [menu addItemWithTitle:@"Dislike"
                             action:@selector(dislike:)
                      keyEquivalent:@""];
  [menuItem setTarget:playback];
  menuItem = [menu addItemWithTitle:@"Skip to Next Song"
                             action:@selector(next:)
                      keyEquivalent:@""];
  [menuItem setTarget:playback];
  menuItem = [menu addItemWithTitle:@"Tired of Song"
                             action:@selector(tired:)
                      keyEquivalent:@""];
  [menuItem setTarget:playback];
  return menu;
}

#pragma mark -

- (void) closeNewStationSheet {
  [window endSheet:newStationSheet];
}

- (void) showNewStationSheet {
  [window beginSheet:newStationSheet completionHandler:nil];
}

- (void) showLoader {
  [self setCurrentView:loadingView];
  [loadingIcon startAnimation:nil];
}

- (void) setCurrentView:(NSView *)view {
  NSView *superview = [window contentView];

  if ([[superview subviews] count] > 0) {
    NSView *prev_view = [superview subviews][0];
    if (prev_view == view) {
      return;
    }
    [superview replaceSubview:prev_view with:view];
    // FIXME: This otherwise looks nicer but it causes the toolbar to flash.
    // [[superview animator] replaceSubview:prev_view with:view];
  } else {
    [superview addSubview:view];
  }

  NSRect frame = [view frame];
  NSRect superFrame = [superview frame];
  frame.size.width = superFrame.size.width;
  frame.size.height = superFrame.size.height;
  [view setFrame:frame];

  [self updateWindowTitle];
}

- (void) migrateDefaults:(NSUserDefaults*) defaults {
  NSDictionary *map = @{
    @"hermes.please-bind-media":        PLEASE_BIND_MEDIA,
    @"hermes.please-scrobble":          PLEASE_SCROBBLE,
    @"hermes.please-scrobble-likes":    PLEASE_SCROBBLE_LIKES,
    @"hermes.only-scrobble-likes":      ONLY_SCROBBLE_LIKED,
    @"hermes.please-growl":             PLEASE_GROWL,
    @"hermes.please-growl-new":         PLEASE_GROWL_NEW,
    @"hermes.please-growl-play":        PLEASE_GROWL_PLAY,
    @"hermes.please-close-drawer":      PLEASE_CLOSE_DRAWER,
    @"hermes.drawer-width":             DRAWER_WIDTH,
    @"hermes.audio-quality":            DESIRED_QUALITY,
    @"hermes.last-pref-pane":           LAST_PREF_PANE
  };

  NSDictionary *d = [defaults dictionaryRepresentation];

  for (NSString *key in d) {
    NSString *newKey = map[key];
    if (newKey == nil) continue;
    [defaults setObject:[defaults objectForKey:key]
                 forKey:map[key]];
    [defaults removeObjectForKey:key];
  }

  NSString *s = [defaults objectForKey:@"hermes.audio-quality"];
  if (s == nil) return;
  if ([s isEqualToString:@"high"]) {
    [defaults setInteger:QUALITY_HIGH forKey:DESIRED_QUALITY];
  } else if ([s isEqualToString:@"med"]) {
    [defaults setInteger:QUALITY_MED forKey:DESIRED_QUALITY];
  } else if ([s isEqualToString:@"low"]) {
    [defaults setInteger:QUALITY_LOW forKey:DESIRED_QUALITY];
  }
}

#pragma mark - NSApplication notifications

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
  // Must do this before the app is activated, or the menu bar doesn't draw.
  // <http://stackoverflow.com/questions/7596643/>
  [self updateStatusItemVisibility:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)aNotification {
  // Clear temporary files left by a prior run, including after a crash.
  NSString *sharedDirectory = [self stateDirectory:@"shared"];
  if (sharedDirectory != nil) {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSError *error = nil;
    if ([fileManager fileExistsAtPath:sharedDirectory] &&
        ![fileManager removeItemAtPath:sharedDirectory error:&error]) {
      NSLog(@"Could not clear shared temporary files: %@", error.localizedDescription);
    } else if (![fileManager createDirectoryAtPath:sharedDirectory
                       withIntermediateDirectories:YES attributes:nil error:&error]) {
      NSLog(@"Could not create shared temporary directory: %@", error.localizedDescription);
    }
  }

  NSUInteger flags = ([NSEvent modifierFlags] &
                      NSEventModifierFlagDeviceIndependentFlagsMask);
  BOOL isOptionPressed = (flags == NSEventModifierFlagOption);

  // Keep the controls in their own row. The automatic modern toolbar style
  // collapses every item into overflow in Hermes' narrow main window.
  window.toolbarStyle = NSWindowToolbarStyleExpanded;
  // Track fullscreen entry and exit to show both panels and restore the toolbar toggle.
  NSNotificationCenter *windowNotifications = [NSNotificationCenter defaultCenter];
  [windowNotifications addObserver:self selector:@selector(mainWindowDidEnterFullScreen:)
                               name:NSWindowDidEnterFullScreenNotification object:window];
  [windowNotifications addObserver:self selector:@selector(mainWindowDidExitFullScreen:)
                               name:NSWindowDidExitFullScreenNotification object:window];
  
  if (isOptionPressed && [self configureLogFile]) {
    _debugMode = YES;
    HMSLog("Starting in debug mode. Log file: %@", self.hermesLogFile);
    [self updateWindowTitle];
  }
  
  window.restorable = YES;
  window.restorationClass = [self class];

  [NSApp activateIgnoringOtherApps:YES];

  NSNotificationCenter *notificationCenter = [NSNotificationCenter defaultCenter];

  [notificationCenter addObserver:self selector:@selector(handlePandoraError:)
                             name:PandoraDidErrorNotification object:nil];

  [notificationCenter addObserver:self selector:@selector(handleStreamError:)
                             name:ASStreamError object:nil];

  [notificationCenter addObserver:self selector:@selector(handlePandoraLoggedOut:)
                             name:PandoraDidLogOutNotification object:nil];

  [notificationCenter addObserver:self selector:@selector(songPlayed:)
                             name:StationDidPlaySongNotification object:nil];

  [notificationCenter addObserver:self selector:@selector(playbackStateChanged:)
                             name:ASStatusChangedNotification object:nil];

  // See http://developer.apple.com/mac/library/qa/qa2004/qa1340.html
  [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver: self
      selector: @selector(receiveSleepNote:)
      name: NSWorkspaceWillSleepNotification object: NULL];

  NSString *savedUsername = [self getSavedUsername];
  NSString *savedPassword = [self getSavedPassword];
  if (savedPassword == nil || [savedPassword isEqualToString:@""] ||
      savedUsername == nil || [savedUsername isEqualToString:@""]) {
    [auth show];
  } else {
    [self showLoader];
    [pandora authenticate:[self getSavedUsername]
                 password:[self getSavedPassword]
                  request:nil];
  }

  NSDictionary *app_defaults = @{
    PLEASE_SCROBBLE:            @"0",
    ONLY_SCROBBLE_LIKED:        @"0",
    PLEASE_GROWL:               @"1",
    PLEASE_GROWL_PLAY:          @"0",
    PLEASE_GROWL_NEW:           @"1",
    PLEASE_BIND_MEDIA:          @"1",
    PLEASE_CLOSE_DRAWER:        @"0",
    ENABLED_PROXY:              @PROXY_SYSTEM,
    PROXY_AUDIO:                @"0",
    DESIRED_QUALITY:            @QUALITY_MED,
    OPEN_DRAWER:                @DRAWER_STATIONS,
    DRAWER_WIDTH:               @(HERMES_MAIN_WINDOW_INITIAL_WIDTH),
    kMediaKeyUsingBundleIdentifiersDefaultsKey:
        [SPMediaKeyTap defaultMediaKeyUserBundleIdentifiers]
  };

  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  [defaults registerDefaults:app_defaults];
  [self migrateDefaults:defaults];
  [playback prepareFirst];

  [self updateAlwaysOnTop:nil];
}

- (void)applicationWillResignActive:(NSNotification *)aNotification {
  [playback saveState];
  [history saveSongs];
}

- (void) applicationWillTerminate: (NSNotification *)aNotification {
  [playback saveState];
  [playback stop];
  [history saveSongs];
}

#pragma mark - NSWindow notification

- (void)windowDidBecomeKey:(NSNotification *)notification {

}

#pragma mark - NSWindowRestoration

+ (void)restoreWindowWithIdentifier:(NSString *)identifier
                              state:(NSCoder *)state
                  completionHandler:(void (^)(NSWindow *, NSError *))done {
  [PlaybackController setPlayOnStart:NO];
  done(nil, nil);
}

#pragma mark -

- (NSString*) getSavedUsername {
  return [[NSUserDefaults standardUserDefaults] stringForKey:USERNAME_KEY];
}

- (NSString*) getSavedPassword {
  return KeychainGetPassword([self getSavedUsername]);
}

- (void) saveUsername: (NSString*) username password: (NSString*) password {
  [[NSUserDefaults standardUserDefaults] setObject:username forKey:USERNAME_KEY];
  KeychainSetItem(username, password);
}

- (void) retry:(id)sender {
  [autoRetry invalidate];
  autoRetry = nil;
  if (lastRequest != nil) {
    [pandora sendRequest:lastRequest];
    lastRequest = nil;
    if ([playback playing] && ([[playback playing] isPlaying] ||
                               [[playback playing] isPaused])) {
      [playback show];
    } else {
      [self showLoader];
    }
  } else if (lastStationErr != nil) {
    [lastStationErr retry];
    [playback show];
    lastStationErr = nil;
  }
}

- (void) tryRetry {
  if (lastRequest != nil || lastStationErr != nil) {
    [self retry:nil];
  }
}

- (NSString*) stateDirectory:(NSString *)file {
  NSFileManager *fileManager = [NSFileManager defaultManager];

  NSString *folder = @"~/Library/Application Support/Hermes/";
  folder = [folder stringByExpandingTildeInPath];
  BOOL hasFolder = YES;

  if ([fileManager fileExistsAtPath: folder] == NO) {
    hasFolder = [fileManager createDirectoryAtPath:folder
                       withIntermediateDirectories:YES
                                        attributes:nil
                                             error:NULL];
  }

  if (!hasFolder) {
    return nil;
  }

  return [folder stringByAppendingPathComponent: file];
}

- (NSString*) appVersion {
  NSDictionary *infoDict = [[NSBundle mainBundle] infoDictionary];
  NSString *shortVersion = [infoDict objectForKey:@"CFBundleShortVersionString"];
  return shortVersion;
}

#pragma mark - Actions

- (IBAction) updateAlwaysOnTop:(id)sender {
  if (PREF_KEY_BOOL(ALWAYS_ON_TOP)) {
    [[self window] setLevel:NSFloatingWindowLevel];
  } else {
    [[self window] setLevel:NSNormalWindowLevel];
  }
}

- (IBAction) activate:(id)sender {
  [NSApp activateIgnoringOtherApps:YES];
  [window makeKeyAndOrderFront:sender];
}

- (IBAction)showMainWindow:(id)sender {
  [self activate:nil];
}

- (IBAction)changelog:(id)sender {
  [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://github.com/HermesApp/Hermes/blob/master/CHANGELOG.md"]];
}

- (IBAction) hermesOnGitHub:(id)sender {
  [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://github.com/HermesApp/Hermes"]];
}

- (IBAction) reportAnIssue:(id)sender {
  [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://github.com/HermesApp/Hermes/issues"]];
}

- (IBAction)hermesHomepage:(id)sender {
  [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"http://hermesapp.org/"]];
}

#pragma mark - Drawer management

/* Remove the drawer toggle and remember where it was in the toolbar. */
- (void)hideDrawerToggleForFullScreen {
  // Save the toolbar position so the drawer toggle can return to it after fullscreen.
  if (drawerToggleHiddenForFullScreen || drawerToggle == nil) return;
  NSToolbar *toolbar = window.toolbar;
  drawerToggleToolbarIndex = [toolbar.items indexOfObjectIdenticalTo:drawerToggle];
  if (drawerToggleToolbarIndex != NSNotFound) {
    [toolbar removeItemAtIndex:(NSUInteger)drawerToggleToolbarIndex];
    drawerToggleHiddenForFullScreen = YES;
  }
}

/* Reinsert the drawer toggle at its saved toolbar position. */
- (void)restoreDrawerToggleAfterFullScreen {
  // Reinsert the toggle at its saved position, accounting for a shorter toolbar.
  if (!drawerToggleHiddenForFullScreen) return;
  [window.toolbar insertItemWithItemIdentifier:drawerToggle.itemIdentifier
                                        atIndex:MIN((NSUInteger)drawerToggleToolbarIndex,
                                                    window.toolbar.items.count)];
  drawerToggleHiddenForFullScreen = NO;
}

/* Show both panels and hide their toggle when the main window enters fullscreen. */
- (void)mainWindowDidEnterFullScreen:(NSNotification *)notification {
  // Fullscreen always shows both side panels, so the toggle is not needed there.
  drawerStateBeforeFullScreen = [PREF_KEY_VALUE(OPEN_DRAWER) integerValue];
  [self hideDrawerToggleForFullScreen];
  [stations showDrawer];
  [history showDrawer];
}

/* Restore the prior panel selection and toolbar item after fullscreen. */
- (void)mainWindowDidExitFullScreen:(NSNotification *)notification {
  // Restore the previous one-panel state and put the toggle back in the toolbar.
  [history hideDrawer];
  [stations hideDrawer];
  PREF_KEY_SET_INT(OPEN_DRAWER, drawerStateBeforeFullScreen);
  [self restoreDrawerToggleAfterFullScreen];
  [self handleDrawer];
}

/* Build a fixed-size template symbol for the History or Stations toolbar toggle. */
- (NSImage *)drawerToggleImageNamed:(NSString *)symbolName
                     accessibility:(NSString *)description {
  // Use a fixed-size template symbol so both toggle icons match in every appearance.
  NSImageSymbolConfiguration *configuration =
      [NSImageSymbolConfiguration configurationWithPointSize:16.0
                                                      weight:NSFontWeightRegular];
  NSImage *image = [NSImage imageWithSystemSymbolName:symbolName
                                  accessibilityDescription:description];
  image = [image imageWithSymbolConfiguration:configuration];
  image.template = YES;
  [image setSize:NSMakeSize(16.0, 16.0)];
  return image;
}

- (void) historyShow {
  [history showDrawer];
  NSImage *symbolImage = [self drawerToggleImageNamed:@"radio.fill" accessibility:@"Show Stations"];
  [drawerToggle setImage:symbolImage];
  [drawerToggle setToolTip: @"Show Stations"];
  drawerToggle.paletteLabel = drawerToggle.label = @"Stations";
}

- (void) stationsShow {
  [stations showDrawer];
  NSImage *symbolImage = [self drawerToggleImageNamed:@"clock.fill" accessibility:@"Show History"];
  [drawerToggle setImage:symbolImage];
  [drawerToggle setToolTip: @"Show History"];
  drawerToggle.paletteLabel = drawerToggle.label = @"History";
}

- (IBAction) showHistoryDrawer:(id)sender {
  if ([PREF_KEY_VALUE(OPEN_DRAWER) intValue] == DRAWER_HISTORY) {
    [history focus];
    return;
  }
  [self historyShow];
  [stations hideDrawer];
  PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_HISTORY);
}

- (IBAction) showStationsDrawer:(id)sender {
  if ([PREF_KEY_VALUE(OPEN_DRAWER) intValue] == DRAWER_STATIONS) {
    [stations focus];
    return;
  }
  [history hideDrawer];
  [self stationsShow];
  PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_STATIONS);
}

- (void) handleDrawer {
  switch ([PREF_KEY_VALUE(OPEN_DRAWER) intValue]) {
    case DRAWER_NONE_HIST:
    case DRAWER_NONE_STA:
      break;
    case DRAWER_HISTORY:
      [self historyShow];
      break;
    case DRAWER_STATIONS:
      [self stationsShow];
      break;
  }
}

- (IBAction) toggleDrawerContent:(id)sender {
  switch ([PREF_KEY_VALUE(OPEN_DRAWER) intValue]) {
    case DRAWER_NONE_HIST:
      [self historyShow];
      PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_HISTORY);
      break;
    case DRAWER_NONE_STA:
      [self stationsShow];
      PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_STATIONS);
      break;
    case DRAWER_HISTORY:
      [self stationsShow];
      [history hideDrawer];
      PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_STATIONS);
      break;
    case DRAWER_STATIONS:
      [stations hideDrawer];
      [self historyShow];
      PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_HISTORY);
      break;
  }
}

- (IBAction) toggleDrawerVisible:(id)sender {
  switch ([PREF_KEY_VALUE(OPEN_DRAWER) intValue]) {
    case DRAWER_NONE_HIST:
      [self historyShow];
      PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_HISTORY);
      break;
    case DRAWER_NONE_STA:
      [self stationsShow];
      PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_STATIONS);
      break;
    case DRAWER_HISTORY:
      [history hideDrawer];
      break;
    case DRAWER_STATIONS:
      [stations hideDrawer];
      break;
  }
}

#pragma mark - Status item display

- (IBAction) updateStatusItemVisibility:(id)sender {
  /* Transform the application appropriately */
  ProcessSerialNumber psn = { 0, kCurrentProcess };
  if (!PREF_KEY_BOOL(STATUS_BAR_ICON)) {
    window.collectionBehavior = NSWindowCollectionBehaviorDefault;
    [window setCanHide:YES];
    TransformProcessType(&psn, kProcessTransformToForegroundApplication);
    statusItem = nil;

    if (sender != nil) {
      /* If we're not executing at process launch, then the menu bar will be shown
         but be unusable until we switch to another application and back to Hermes */
      NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
      NSURL *dockURL = [workspace URLForApplicationWithBundleIdentifier:@"com.apple.dock"];
      if (dockURL != nil) {
        NSWorkspaceOpenConfiguration *configuration =
            [NSWorkspaceOpenConfiguration configuration];
        [workspace openApplicationAtURL:dockURL
                           configuration:configuration
                       completionHandler:nil];
      }
      [NSApp activateIgnoringOtherApps:YES];
    }
    [self updateDockIcon:sender];
    return;
  }

  window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorTransient;

  if (sender != nil) {
    /* If we're not executing at process launch, then the menu bar will remain visible
       but unusable; hide/show Hermes to fix it, but stop the window from hiding with it */
    [window setCanHide:NO];

    /* Causes underlying window to activate briefly, but no other solution I could find */
    [NSApp hide:nil];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
      TransformProcessType(&psn, kProcessTransformToUIElementApplication);
      [NSApp activateIgnoringOtherApps:YES];
      [[NSApp mainWindow] makeKeyAndOrderFront:nil]; // restores mouse cursor
    });
  }

  statusItem = [[NSStatusBar systemStatusBar]
                    statusItemWithLength:NSVariableStatusItemLength];
  statusItem.menu = statusBarMenu;
  [statusItem.button addConstraint:
   [NSLayoutConstraint constraintWithItem:statusItem.button
                                attribute:NSLayoutAttributeWidth
                                relatedBy:NSLayoutRelationLessThanOrEqual
                                   toItem:nil
                                attribute:NSLayoutAttributeNotAnAttribute
                               multiplier:0
                                 constant:STATUS_BAR_MAX_WIDTH]];

  [self updateStatusItem:sender];
}

- (NSImage *)buildPlayPauseAlbumArtImage:(NSSize)size {
    // 1. Create a blank transparent base canvas to satisfy macOS window/dock padding requirements
    NSImage *paddedIconCanvas = [[NSImage alloc] initWithSize:size];
    
    // 2. Fetch the source album art image or fallback asset
    NSData *data = [playback lastImg];
    NSImage *baseArtwork = (data) ? [[NSImage alloc] initWithData:data] :
                                    [NSImage imageNamed:@"missing-album"];
    
    // Calculate standard macOS safe zone dimensions (81.25% of absolute width/height)
    CGFloat safeSize = size.width * 0.8125;
    CGFloat canvasPadding = (size.width - safeSize) / 2.0;
    NSRect safeContentRect = NSMakeRect(canvasPadding, canvasPadding, safeSize, safeSize);
    
    [paddedIconCanvas lockFocus];
    
    // Clear background to keep the padding area perfectly transparent
    [[NSColor clearColor] set];
    NSRectFill(NSMakeRect(0, 0, size.width, size.height));
    
    // 3. Draw a rounded clip path over the safe zone to ensure neat album corners
    // macOS rounded icon corner radius is roughly 22.3% of the target canvas size
    CGFloat cornerRadius = safeSize * 0.223;
    NSBezierPath *clipPath = [NSBezierPath bezierPathWithRoundedRect:safeContentRect
                                                             xRadius:cornerRadius
                                                             yRadius:cornerRadius];
    
    // Save graphics state before applying clip so it doesn't limit the overlay shadow bounds
    [NSGraphicsContext saveGraphicsState];
    [clipPath addClip];
    
    // Draw base album artwork scaled to fit the rounded safe zone bounds
    [baseArtwork drawInRect:safeContentRect
                   fromRect:NSZeroRect
                  operation:NSCompositingOperationSourceOver
                   fraction:1.0];
                   
    [NSGraphicsContext restoreGraphicsState];
    
    // 4. Draw the play/pause overlay image inside the safe zone bounds
    if (data && PREF_KEY_BOOL(ALBUM_ART_PLAY_PAUSE)) {
        NSImage *overlay = [NSImage imageNamed:(playback.playing.isPlaying) ? @"play" : @"pause"];
        
        // Scale play/pause icon relative to the padded safe content frame size (not the full canvas)
        CGFloat playPauseSize = safeSize * (2.0 / 3.0);
        CGFloat playPauseOffset = canvasPadding + (safeSize - playPauseSize) / 2.0;
        
        // Configure shadow properties natively matching modern CoreGraphics context parameters
        CGContextRef currentContext = [NSGraphicsContext currentContext].CGContext;
        CGContextSetShadowWithColor(currentContext, CGSizeMake(0, 0), 12.0, [NSColor whiteColor].CGColor);
        
        NSRect overlayRect = NSMakeRect(playPauseOffset, playPauseOffset, playPauseSize, playPauseSize);
        
        [overlay drawInRect:overlayRect
                   fromRect:NSZeroRect
                  operation:NSCompositingOperationSourceAtop
                   fraction:0.50];
    }
    
    [paddedIconCanvas unlockFocus];
    return paddedIconCanvas;
}



- (IBAction) updateDockIcon:(id)sender {
  if (PREF_KEY_BOOL(DOCK_ICON_ALBUM_ART)) {
    NSSize size = {.width = 1024, .height = 1024};
    [NSApp setApplicationIconImage:[self buildPlayPauseAlbumArtImage:size]];
  } else {
    [NSApp setApplicationIconImage:nil];
  }
}

- (IBAction) updateStatusItem:(id)sender {
  
  if (!PREF_KEY_BOOL(STATUS_BAR_ICON)) {
    [self updateDockIcon:sender];
    return;
  }
  
  NSImage *icon;
  NSSize size = {.width = 18, .height = 18};

  if (PREF_KEY_BOOL(STATUS_BAR_ICON_BW)) {
    
    icon = [NSImage imageNamed:(playback.playing.isPlaying) ?
            @"Pandora-Menu-Dark-Play" : @"Pandora-Menu-Dark-Pause"];
    [icon setTemplate:YES];
    
  } else if (PREF_KEY_BOOL(STATUS_BAR_ICON_ALBUM)) {
    
    icon = [self buildPlayPauseAlbumArtImage:size];
    
  } else {
    // Use color application image
//    icon = [NSImage imageNamed:@"pandora"];
    icon = [[NSApplication sharedApplication] applicationIconImage];
  }

  // Set image size, then set status bar icon
  [icon setSize:size];
  NSStatusBarButton *button = statusItem.button;
  button.image = icon;
  
  // Optionally show song title in status bar
  NSString *title = nil;
  if (PREF_KEY_BOOL(STATUS_BAR_SHOW_SONG))
    title = playback.playing.playingSong.title;

  if (title) {
    button.imagePosition = NSImageLeft;
    button.lineBreakMode = NSLineBreakByTruncatingTail;
    button.title = title;
    
    if (floor(NSAppKitVersionNumber) <= NSAppKitVersionNumber10_11) {
      // baseline is now correct with NSStatusItem changes in 10.12

      NSMutableAttributedString *attributedTitle = [button.attributedTitle mutableCopy];
      NSRange titleRange = NSMakeRange(0, attributedTitle.length);
      
      [attributedTitle addAttributes:@{NSBaselineOffsetAttributeName: @1} range:titleRange];
      button.attributedTitle = attributedTitle;
    }
    
    statusItem.length = NSVariableStatusItemLength;
  } else {
    button.title = @"";
    button.imagePosition = NSImageOnly;
    statusItem.length = NSSquareStatusItemLength;
  }
}

#pragma mark - Internal notifications

- (void) songPlayed:(NSNotification*) not {
  Station *s = [not object];
  Song *playing = [s playingSong];
  if (playing != nil) {
    nowPlaying.title = [@"Now Playing: " stringByAppendingString:s.name];
    currentSong.title = playing.title;
    currentArtist.title = playing.artist;
    currentArtist.hidden = NO;
    currentAlbum.title = playing.album;
    currentAlbum.hidden = NO;
    statusItem.button.toolTip = [NSString stringWithFormat:@"Song: %@\nArtist: %@\nAlbum: %@\nStation: %@", playing.title, playing.artist, playing.album, s.name];
  } else {
    nowPlaying.title = @"Now Playing";
    currentSong.title = @"(none)";
    currentArtist.hidden = YES;
    currentAlbum.title = @"(none)";
    currentAlbum.hidden = YES;
    statusItem.button.toolTip = nil;
  }
}

- (void)playbackStateChanged:(NSNotification*) not {
  AudioStreamer *stream = [not object];
  BOOL streamIsPlaying = [stream isPlaying];
  if (streamIsPlaying) {
    [playbackState setTitle:@"Pause"];
    [playbackState setImage:[NSImage imageNamed:NSImageNameTouchBarPauseTemplate]];
  } else {
    [playbackState setTitle:@"Play"];
    [playbackState setImage:[NSImage imageNamed:NSImageNameTouchBarPlayTemplate]];
  }
  [self updateWindowTitle];
  [self updateStatusItem:nil];

  if ([MPNowPlayingInfoCenter class]) {
    MPNowPlayingInfoCenter *nowPlayingInfoCenter = [MPNowPlayingInfoCenter defaultCenter];
    if (streamIsPlaying) {
      Station *playing = [playback playing];
      Song *song = [playing playingSong];
      double progress = 0, duration = 0;
      [playing progress:&progress];
      [playing duration:&duration];
      nowPlayingInfoCenter.playbackState = MPNowPlayingPlaybackStatePlaying;
      nowPlayingInfoCenter.nowPlayingInfo = @{
        MPNowPlayingInfoPropertyMediaType: @(MPNowPlayingInfoMediaTypeAudio),
        MPMediaItemPropertyArtist: song.artist,
        MPMediaItemPropertyAlbumTitle: song.album,
        MPMediaItemPropertyTitle: song.title,
        MPNowPlayingInfoPropertyElapsedPlaybackTime: @(progress),
        MPNowPlayingInfoPropertyPlaybackRate: @(1.),
        @"playbackDuration": @(duration) // XXX MPMediaItemPropertyPlaybackDuration not exposed in 10.12 SDK
      };
    } else if ([stream isPaused])
      nowPlayingInfoCenter.playbackState = MPNowPlayingPlaybackStatePaused;
    else if ([stream isDone])
      nowPlayingInfoCenter.playbackState = MPNowPlayingPlaybackStateStopped;
    else
      nowPlayingInfoCenter.playbackState = MPNowPlayingPlaybackStateUnknown;
  }
}

- (void) receiveSleepNote: (NSNotification*) note {
  [[playback playing] pause];
}

- (void) handleStreamError: (NSNotification*) notification {
  lastStationErr = [notification object];
  [self setCurrentView:errorView];
  NSString *err = [lastStationErr streamNetworkError];
  [errorLabel setStringValue:err];
  [window orderFront:nil];
}

- (void) handlePandoraError: (NSNotification*) notification {
  NSDictionary *info = [notification userInfo];
  NSString *err      = info[@"error"];
  NSNumber *nscode   = info[@"code"];
  NSLogd(@"error received %@", info);
  /* If this is a generic error (like a network error) it's possible to retry.
   Otherewise if it's a Pandora error (with a code listed) there's likely
   nothing we can do about it */
  [errorButton setHidden:FALSE];
  lastRequest = nil;
  int code = [nscode intValue];
  NSString *other = [Pandora stringForErrorCode:code];
  if (other != nil) {
    err = other;
  }

  if (nscode != nil) {
    [errorButton setHidden:TRUE];

    switch (code) {
      case INVALID_SYNC_TIME:
      case INVALID_AUTH_TOKEN: {
        NSString *user = [self getSavedUsername];
        NSString *pass = [self getSavedPassword];
        if (user == nil || pass == nil) {
          [[playback playing] pause];
          [auth authenticationFailed:notification error:err];
        } else {
          [pandora logoutNoNotify];
          [pandora authenticate:user
                       password:pass
                        request:info[@"request"]];
        }
        return;
      }

        /* Oddly enough, the same error code is given our for invalid login
         information as is for invalid partner login information... */
      case INVALID_PARTNER_LOGIN:
      case INVALID_USERNAME:
      case INVALID_PASSWORD:
        [[playback playing] pause];
        [auth authenticationFailed:notification error:err];
        return;

      case NO_SEEDS_LEFT:
        [station seedFailedDeletion:notification];
        return;

      default:
        break;
    }
  }

  lastRequest = [notification userInfo][@"request"];
  [self setCurrentView:errorView];
  [errorLabel setStringValue:err];
  [window orderFront:nil];
  [autoRetry invalidate];

  // From the unofficial Pandora API documentation ( http://6xq.net/playground/pandora-apidoc/json/errorcodes/ ):
  // code 0 == INTERNAL, "It can denote that your account has been temporarily blocked due to having too frequent station.getPlaylist calls."
  // code 1039 == PLAYLIST_EXCEEDED, "Returned on excessive calls to station.getPlaylist. Error self clears (probably 1 hour)."
  if (code != 0 && code != 1039) {
    autoRetry = [NSTimer scheduledTimerWithTimeInterval:20
                                                 target:self
                                               selector:@selector(retry:)
                                               userInfo:nil
                                                repeats:NO];
  }
}

- (void) handlePandoraLoggedOut: (NSNotification*) notification {
  [stations reset];
  [playback reset];
  [stations hideDrawer];
  [history hideDrawer];
  [station editStation:nil];

  /* Remove our credentials */
  [self saveUsername:@"" password:@""];
  [auth show];
}

#pragma mark - User interface validation

- (BOOL)validateToolbarItem:(NSToolbarItem *)toolbarItem {
  if (![[self pandora] isAuthenticated]) {
    return NO;
  }
  return YES;
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
  SEL action = [menuItem action];

  if (action == @selector(showHistoryDrawer:) || action == @selector(showStationsDrawer:) || action == @selector(toggleDrawerVisible:)) {
    if (!self.pandora.isAuthenticated)
      return NO;

    NSInteger openDrawer = [PREF_KEY_VALUE(OPEN_DRAWER) integerValue];
    NSControlStateValue state = NSControlStateValueOff;
    if (action == @selector(showHistoryDrawer:)) {
      if (openDrawer == DRAWER_NONE_HIST)
        state = NSControlStateValueMixed;
      else if (openDrawer == DRAWER_HISTORY)
        state = NSControlStateValueOn;
    } else if (action == @selector(showStationsDrawer:)) {
      if (openDrawer == DRAWER_NONE_STA)
        state = NSControlStateValueMixed;
      else if (openDrawer == DRAWER_STATIONS)
        state = NSControlStateValueOn;
    } else {
      if (openDrawer == DRAWER_HISTORY || openDrawer == DRAWER_STATIONS)
        [menuItem setTitle:@"Hide Drawer"];
      else
        [menuItem setTitle:@"Show Drawer"];
    }
    [menuItem setState:state];
  }

  return YES;
}

- (void)updateWindowTitle {
  NSString *debugTitlePrefix = self.debugMode ? DEBUG_MODE_TITLE_PREFIX : @"";
  if (playback.playing != nil) {
    [window setTitle:[NSString stringWithFormat:@"%@%@", debugTitlePrefix, playback.playing.name]];
  } else {
    [window setTitle:[NSString stringWithFormat:@"%@Hermes", debugTitlePrefix]];
  }
}

#pragma mark - Logging facility

- (BOOL)configureLogFile {
  NSString *hermesStandardizedLogPath = [HERMES_LOG_DIRECTORY_PATH stringByStandardizingPath];
  NSError *error = nil;
  BOOL logPathCreated = [[NSFileManager defaultManager] createDirectoryAtPath:hermesStandardizedLogPath
                                                  withIntermediateDirectories:YES
                                                                   attributes:nil
                                                                        error:&error];
  if (!logPathCreated) {
    NSLog(@"Hermes: failed to create logging directory \"%@\". Logging is disabled.", hermesStandardizedLogPath);
    return NO;
  }
  
#define CURRENTTIMEBYTES 50
  // Use unlocalized, fixed-format date functions as prescribed in
  // "Data Formatting Guide" section "Consider Unix Functions for Fixed-Format, Unlocalized Dates"
  // https://developer.apple.com/library/ios/documentation/cocoa/Conceptual/DataFormatting/Articles/dfDateFormatting10_4.html
  time_t now;
  struct tm *localNow;
  char currentDateTime[CURRENTTIMEBYTES];
  
  time(&now);
  localNow = localtime(&now);
  strftime_l(currentDateTime, CURRENTTIMEBYTES, "%Y-%m-%d_%H:%M:%S_%z", localNow, NULL);
  
  _hermesLogFile = [[NSString stringWithFormat:@"%@/HermesLog_%s.log", HERMES_LOG_DIRECTORY_PATH, currentDateTime] stringByStandardizingPath];
  static dispatch_once_t onceTokenForOpeningLogFile = 0;
  dispatch_once(&onceTokenForOpeningLogFile, ^{
    self->_hermesLogFileHandle = fopen([self.hermesLogFile cStringUsingEncoding:NSUTF8StringEncoding], "a");
    setvbuf(self.hermesLogFileHandle, NULL, _IOLBF, 0);
  });
  return YES;
}

- (void)logMessage:(NSString *)message {
#if DEBUG
    // Keep old behavior of DEBUG mode.
    NSLog(@"%@", message);
#endif
    
    if (self.debugMode) {
      if (self.hermesLogFileHandle) {
        fprintf(self.hermesLogFileHandle, "%s\n", [message cStringUsingEncoding:NSUTF8StringEncoding]);
      } else {
#ifndef DEBUG
        // Fall back on NSLog if the log file did not open properly.
        NSLog(@"%@", message);
#endif
      }
    }
}

#pragma mark - QLPreviewPanelController

- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
  return YES;
}

- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
  panel.dataSource = playback;
  panel.delegate = playback;
}

- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
  panel.dataSource = nil;
  panel.delegate = nil;
}


#pragma mark - Lyrics
- (void)showLyricsForSong:(Song *)song{
  [self->lyrics populateLyricsPanel:song];
  [lyrics showLyricsPanel];
}

- (void)populateLyricsForSong:(Song *) song{
  [self->lyrics populateLyricsPanel:song];
}

@end
