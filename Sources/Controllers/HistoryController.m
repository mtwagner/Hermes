//
//  HistoryController.m
//  Hermes
//
//  Created by Alex Crichton on 10/9/11.
//

#import "HistoryController.h"
#import "FileReader.h"
#import "FMEngine/NSString+FMEngine.h"
#import "PlaybackController.h"
#import "PreferencesController.h"
#import "Notifications.h"
#import "Views/HermesMainWindow.h"

#define HISTORY_LIMIT 20

@interface HistoryController ()
@property (nonatomic) BOOL panelLayoutUpdatePending;
@end

@implementation HistoryController

@synthesize songs, controller;

- (void)updateCollectionItemWidth {
  CGFloat width = NSWidth(collection.enclosingScrollView.contentView.bounds);
  if (width <= 0.0) return;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  NSSize itemSize = NSMakeSize(width, 41.0);
  [collection setMinItemSize:itemSize];
  [collection setMaxItemSize:itemSize];
#pragma clang diagnostic pop
}

- (void) awakeFromNib {
  [super awakeFromNib];
  historyPanel.styleMask = NSWindowStyleMaskBorderless;
  // Match the main window's minimum width for both side panels.
  historyPanel.contentMinSize = NSMakeSize(HERMES_MAIN_WINDOW_INITIAL_WIDTH, 0.0);
  historyPanel.movableByWindowBackground = NO;
  historyPanel.hasShadow = YES;
  // Keep the panel in the same Space as the fullscreen main window.
  historyPanel.collectionBehavior |= NSWindowCollectionBehaviorFullScreenAuxiliary;
  historyPanel.contentView.wantsLayer = YES;
  historyPanel.contentView.layer.borderWidth = HERMES_PANEL_BORDER_WIDTH;
  historyPanel.contentView.layer.borderColor = NSColor.separatorColor.CGColor;
  historyPanel.contentView.layer.cornerRadius = 0.0;
  historyPanel.delegate = self;
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(mainWindowDidResize:)
                                               name:NSWindowDidResizeNotification
                                             object:[HMSAppDelegate window]];
}

/* Keep the visible History panel aligned after the main window finishes resizing. */
- (void)mainWindowDidResize:(NSNotification *)notification {
  // Coalesce resize bursts into one panel position update.
  if (self.panelLayoutUpdatePending) return;
  self.panelLayoutUpdatePending = YES;

  // Wait until AppKit finishes laying out the main window, then keep this panel aligned.
  dispatch_async(dispatch_get_main_queue(), ^{
    dispatch_async(dispatch_get_main_queue(), ^{
      self.panelLayoutUpdatePending = NO;
      if (self->historyPanel.isVisible) [self positionHistoryPanelRelativeToMainWindow];
    });
  });
}

/* Calculate the History panel's windowed or fullscreen frame and apply it. */
- (void)positionHistoryPanelRelativeToMainWindow {
  // Use the shared layout calculation for both windowed and fullscreen placement.
  NSWindow *mainWindow = [HMSAppDelegate window];
  NSRect panelFrame = HermesPanelFrameForMainWindow(mainWindow, historyPanel.frame.size, YES);
  [historyPanel setFrame:panelFrame display:YES];
}

- (void) loadSavedSongs {
  NSLogd(@"loading saved songs");
  NSString *historySaveStatePath = [HMSAppDelegate stateDirectory:@"history.savestate"];
  if (historySaveStatePath == nil) return;

  reader = [FileReader readerForFile:historySaveStatePath completionHandler:^(NSData *data, NSError *err) {
    if (err) return;
    assert(data != nil);

    // Keep reading existing history files until Song adopts NSSecureCoding.
    NSError *error = nil;
    NSSet *allowedClasses = [NSSet setWithArray:@[
        [NSArray class],
        [Song class] // Replace with your actual model class name(s)
    ]];
    NSArray *s = [NSKeyedUnarchiver unarchivedObjectOfClasses:allowedClasses
                                                     fromData:data
                                                        error:&error];
    if (!s) {
        NSLog(@"Failed to unarchive songs: %@", error.localizedDescription);
    }
    
    for (Song *song in s) {
      if ([self->songs indexOfObject:song] == NSNotFound)
        [self->controller addObject:song];
    }

    self->reader = nil;
  }];
  [reader start];
}

- (void) insertObject:(Song *)s inSongsAtIndex:(NSUInteger)index {
  [songs insertObject:s atIndex:index];
}

- (void) removeObjectFromSongsAtIndex:(NSUInteger)index {
  [songs removeObjectAtIndex:index];
}

- (void) addSong:(Song *)song {
  if (songs == nil) {
    [self loadSavedSongs];
    songs = [NSMutableArray array];
  }
  [self insertObject:song inSongsAtIndex:0];

  [[NSDistributedNotificationCenter defaultCenter]
    postNotificationName:HistoryControllerDidPlaySongDistributedNotification
                  object:@"hermes"
                userInfo:[song toDictionary]
                deliverImmediately: YES];

  while ([songs count] > HISTORY_LIMIT) {
    [self removeObjectFromSongsAtIndex:HISTORY_LIMIT];
  }
}

- (BOOL) saveSongs {
  NSString *path = [HMSAppDelegate stateDirectory:@"history.savestate"];
  if (path == nil) {
    return NO;
  }

  NSError *error = nil;
  // Preserve compatibility with existing history files for now.
  NSData *data = [NSKeyedArchiver archivedDataWithRootObject:songs
                                     requiringSecureCoding:NO
                                                     error:&error];

  BOOL saved = NO;
  if (data) {
      saved = [data writeToFile:path options:NSDataWritingAtomic error:&error];
  }  
  return saved;
}

- (Song*) selectedItem {
  NSUInteger selection = [controller selectionIndex];
  if (selection == NSNotFound) {
    return nil;
  }
  
  Song* song = songs[selection];
  // Update Lyrics panel to dsiplay selected song's lyrics. 
  [HMSAppDelegate populateLyricsForSong:song];
  return song;
}

- (Pandora*) pandora {
  return [HMSAppDelegate pandora];
}

- (void) setEnabledState:(BOOL)enabled allowRating:(BOOL)ratingEnabled {
  [pandoraSong setEnabled:enabled];
  [pandoraArtist setEnabled:enabled];
  [pandoraAlbum setEnabled:enabled];
  [lyrics setEnabled:enabled];
  [like setEnabled:ratingEnabled];
  [dislike setEnabled:ratingEnabled];
}

- (void) updateUI {
  Song *song = [self selectedItem];
  int rating = 0;
  if (song && [[song station] shared]) {
    [self setEnabledState:YES allowRating:NO];
  }
  else if (song) {
    [self setEnabledState:YES allowRating:YES];
    rating = [[song nrating] intValue];
  }
  else {
    [self setEnabledState:NO allowRating:NO];
  }

  if (rating == -1) {
    [like setState:NSControlStateValueOff];
    [dislike setState:NSControlStateValueOn];
  }
  else if (rating == 0) {
    [like setState:NSControlStateValueOff];
    [dislike setState:NSControlStateValueOff];
  }
  else if (rating == 1) {
    [like setState:NSControlStateValueOn];
    [dislike setState:NSControlStateValueOff];
  }
}

- (IBAction) dislikeSelected:(id)sender {
  Song* song = [self selectedItem];
  if (!song) return;
  [[HMSAppDelegate playback] rate:song as:NO];
}

- (IBAction) likeSelected:(id)sender {
  Song* song = [self selectedItem];
  if (!song) return;
  [[HMSAppDelegate playback] rate:song as:YES];
}

- (IBAction)gotoSong:(id)sender {
  Song* s = [self selectedItem];
  if (s == nil) return;
  NSURL *url = [NSURL URLWithString:[s titleUrl]];
  [[NSWorkspace sharedWorkspace] openURL:url];
}

- (IBAction)gotoArtist:(id)sender {
  Song* s = [self selectedItem];
  if (s == nil) return;
  NSURL *url = [NSURL URLWithString:[s artistUrl]];
  [[NSWorkspace sharedWorkspace] openURL:url];
}

- (IBAction)gotoAlbum:(id)sender {
  Song* s = [self selectedItem];
  if (s == nil) return;
  NSURL *url = [NSURL URLWithString:[s albumUrl]];
  [[NSWorkspace sharedWorkspace] openURL:url];
}

- (void)windowDidResize:(NSNotification *)notification {
  if (notification.object != historyPanel) return;
  [self updateCollectionItemWidth];
  // Do not replace the saved windowed width with the temporary fullscreen width.
  if (([HMSAppDelegate window].styleMask & NSWindowStyleMaskFullScreen) != 0) return;
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  [defaults setInteger:historyPanel.contentView.frame.size.width
                forKey:DRAWER_WIDTH];
}

- (void)windowWillClose:(NSNotification *)notification {
  if (notification.object != historyPanel) return;
  PREF_KEY_SET_INT(OPEN_DRAWER, DRAWER_NONE_HIST);
}

- (void) showDrawer {
  NSWindow *mainWindow = [HMSAppDelegate window];
  BOOL isFullScreen = (mainWindow.styleMask & NSWindowStyleMaskFullScreen) != 0;
  historyPanel.contentMinSize = NSMakeSize(
      isFullScreen ? 0.0 : HERMES_MAIN_WINDOW_INITIAL_WIDTH, 0.0);

  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSInteger savedWidth = [defaults integerForKey:DRAWER_WIDTH];
  if (!isFullScreen && savedWidth > 0) {
    NSSize contentSize = historyPanel.contentView.frame.size;
    contentSize.width = savedWidth;
    [historyPanel setContentSize:contentSize];
  }
  [self updateCollectionItemWidth];

  [self positionHistoryPanelRelativeToMainWindow];

  // Put fullscreen panels above the main window; keep windowed panels below it.
  historyPanel.level = isFullScreen ? NSFloatingWindowLevel : NSNormalWindowLevel;
  if (historyPanel.parentWindow != mainWindow || isFullScreen) {
    [historyPanel.parentWindow removeChildWindow:historyPanel];
    [mainWindow addChildWindow:historyPanel
                       ordered:isFullScreen ? NSWindowAbove : NSWindowBelow];
  }
  [historyPanel makeKeyAndOrderFront:nil];
  if (isFullScreen) {
    [historyPanel orderWindow:NSWindowAbove relativeTo:mainWindow.windowNumber];
  }
  [self focus];
}

- (void) hideDrawer {
  [historyPanel.parentWindow removeChildWindow:historyPanel];
  [historyPanel close];
}

- (void) focus {
  [historyPanel makeFirstResponder:collection];
}

- (IBAction) showLyrics:(id)sender {
  Song* s = [self selectedItem];
  if (s == nil) return;
  [spinner setHidden:NO];
  [HMSAppDelegate showLyricsForSong:s];
  [spinner setHidden:YES];
}

@end
