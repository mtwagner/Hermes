//
//  LyricsController.m
//  Hermes
//
//  Created by mtwagner on 11/13/26.
//

#import "LyricsController.h"
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@class LyricsShareCleanupDelegate;

@interface LyricsController ()
// Keep the file URL until the picker either closes or starts a share.
@property (strong) NSURL *pendingTemporaryShareFileURL;
// Keep each service delegate alive until its share finishes.
@property (strong) NSMutableSet<LyricsShareCleanupDelegate *> *activeShareCleanupDelegates;
@end

/* Build a readable, filesystem-safe filename and keep it within the component length limit. */
static NSString *LyricsShareFilename(NSString *title, NSString *artist) {
  NSString *safeTitle = title.length > 0 ? title : @"Untitled";
  NSString *safeArtist = artist.length > 0 ? artist : @"Unknown Artist";
  NSString *rawName = [NSString stringWithFormat:@"%@ by %@", safeTitle, safeArtist];

  // Treat punctuation and control characters as word breaks in the filename.
  NSMutableCharacterSet *separators = [[NSCharacterSet punctuationCharacterSet] mutableCopy];
  [separators formUnionWithCharacterSet:[NSCharacterSet controlCharacterSet]];

  NSMutableArray<NSString *> *words = [NSMutableArray array];
  NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
  for (NSString *part in [rawName componentsSeparatedByCharactersInSet:separators]) {
    for (NSString *word in [part componentsSeparatedByCharactersInSet:whitespace]) {
      if (word.length > 0) [words addObject:word];
    }
  }

  // Normalize the characters before limiting the filename length.
  NSString *baseName = [words componentsJoinedByString:@" "];
  if (baseName.length == 0) baseName = @"Lyrics";
  baseName = [baseName decomposedStringWithCanonicalMapping];

  // Leave room for .txt within the 255 UTF-16-unit HFS+ component limit.
  const NSUInteger maximumBaseLength = 251;
  if (baseName.length > maximumBaseLength) {
    // Stop at a composed character boundary so a visible character stays intact.
    NSRange nextCharacter = [baseName rangeOfComposedCharacterSequenceAtIndex:maximumBaseLength];
    baseName = [baseName substringToIndex:nextCharacter.location];
  }

  return [baseName stringByAppendingPathExtension:@"txt"];
}

/* Own the temporary file until the selected service reports its result. */
@interface LyricsShareCleanupDelegate : NSObject <NSSharingServiceDelegate>
@property (strong) NSURL *fileURL;
@property (copy) void (^completion)(LyricsShareCleanupDelegate *delegate);
- (void)finishSharingWithOutcome:(NSString *)outcome error:(NSError *)error;
@end

@implementation LyricsShareCleanupDelegate

/* Log the share result, delete its folder, and release the controller's reference. */
- (void)finishSharingWithOutcome:(NSString *)outcome error:(NSError *)error {
  NSURL *shareDirectoryURL = [self.fileURL URLByDeletingLastPathComponent];
  NSString *loggedOutcome = error == nil
      ? outcome
      : [NSString stringWithFormat:@"%@ (%@)", outcome, error.localizedDescription];
  NSError *cleanupError = nil;
  BOOL removed = [[NSFileManager defaultManager] removeItemAtURL:shareDirectoryURL
                                                          error:&cleanupError];
  if (removed) {
    NSLog(@"%@; deleted temporary share file %@.", loggedOutcome, self.fileURL.path);
  } else {
    NSLog(@"%@; failed to delete temporary share file %@: %@.", loggedOutcome,
          self.fileURL.path, cleanupError.localizedDescription);
  }

  void (^completion)(LyricsShareCleanupDelegate *) = self.completion;
  self.completion = nil;
  if (completion) completion(self);
}

/* Delete the temporary folder once the service confirms that sharing completed. */
- (void)sharingService:(NSSharingService *)sharingService didShareItems:(NSArray *)items {
  [self finishSharingWithOutcome:@"Sharing completed" error:nil];
}

/* Delete the temporary folder if the service fails or the user cancels that share. */
- (void)sharingService:(NSSharingService *)sharingService
     didFailToShareItems:(NSArray *)items
                   error:(NSError *)error {
  [self finishSharingWithOutcome:@"Sharing failed or was canceled" error:error];
}

@end

@implementation LyricsController

- (void)showLyricsPanel {
  lyricsPanel.becomesKeyOnlyIfNeeded = NO;
  [lyricsPanel.toolbar validateVisibleItems];
  [lyricsPanel makeKeyAndOrderFront:nil];
}

- (void)populateLyricsPanel:(Song *)song {
  self.song = song;
  if (song.lyrics)
    [lyrics setString:song.lyrics];
  
  [lyrics setAlignment:NSTextAlignmentCenter];

  NSString *panelTitle = @"Title";
  if (song.artist && song.title)
    panelTitle = [NSString stringWithFormat: @"\"%@\" by %@", song.title, song.artist];
  [lyricsPanel setTitle:panelTitle];
}

- (void)saveLyrics:(id)sender {
  // 1. Create and configure the save panel
  NSSavePanel *savePanel = [NSSavePanel savePanel];
  savePanel.title = @"Save Lyrics";
  savePanel.nameFieldStringValue = [NSString
                                    stringWithFormat:@"%@ by %@.txt", self.song.title, self.song.artist];
  savePanel.canCreateDirectories = YES;
  // Optional: Restrict allowed file types (macOS 11.0+)
  savePanel.allowedContentTypes = @[UTTypePlainText];

  // 2. Present the panel asynchronously
  [savePanel beginWithCompletionHandler:^(NSModalResponse result) {
    if (result == NSModalResponseOK) {
      NSURL *fileURL = savePanel.URL;

      // content to write, default to full text.
      NSString *contentToSave = [self->lyrics string];

      // get selected range
      NSRange selectedRange = [self->lyrics selectedRange];
      if (selectedRange.location != NSNotFound && selectedRange.length > 0) {
        // content to write, if portion selected.
        contentToSave = [contentToSave substringWithRange:selectedRange];
      }

      NSError *error = nil;
      BOOL success = [contentToSave writeToURL:fileURL
                                    atomically:YES
                                      encoding:NSUTF8StringEncoding
                                         error:&error];
      if (!success) {
        NSLog(@"Failed to save file: %@", error.localizedDescription);
      }
    }
  }];
}

#pragma mark - Sharing Service
- (void)awakeFromNib {
  self.shareToolbarItem.delegate = self;
}

/* Return selected lyrics as text, or make a temporary file when sharing all lyrics. */
- (NSArray *)itemsForSharingServicePickerToolbarItem:
    (NSSharingServicePickerToolbarItem *)pickerToolbarItem {

  NSString *content = [self->lyrics string];
  // Return nothing.
  if (content.length == 0) {
      return @[];
  }
  
  // get selected range
  NSRange selectedRange = [self->lyrics selectedRange];
  if (selectedRange.location != NSNotFound && selectedRange.length > 0) {
    // content to share, if portion selected.
    content = [content substringWithRange:selectedRange];
    content = [NSString stringWithFormat:@"%@\n\n\t- \"%@\" by %@", content,
                                         self.song.title, self.song.artist];
    // return selected substring
    return @[content];
  }

  // AppKit may ask for the same share items more than once while the picker is open.
  if (self.pendingTemporaryShareFileURL != nil) {
    return @[self.pendingTemporaryShareFileURL];
  }

  // Use a readable timestamp for the share folder name.
  NSDateFormatter *timestampFormatter = [[NSDateFormatter alloc] init];
  timestampFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  timestampFormatter.dateFormat = @"yyyy-MM-dd_HH-mm-ss-SSS";
  NSString *directoryName = [NSString stringWithFormat:@"Lyrics-%@",
      [timestampFormatter stringFromDate:[NSDate date]]];

  // Build each path as a file URL so path components stay separate.
  NSString *sharedDirectory = [HMSAppDelegate stateDirectory:@"shared"];
  if (sharedDirectory == nil) return @[];
  NSURL *temporaryDirectoryURL =
      [NSURL fileURLWithPath:sharedDirectory isDirectory:YES];
  NSURL *shareDirectoryURL =
      [temporaryDirectoryURL URLByAppendingPathComponent:directoryName isDirectory:YES];
  NSFileManager *fileManager = [NSFileManager defaultManager];
  NSError *error = nil;
  if (![fileManager createDirectoryAtURL:shareDirectoryURL
             withIntermediateDirectories:YES
	                              attributes:nil
                                   error:&error]) {
    NSLog(@"Failed to create temp directory for sharing: %@", error);
    return @[];
  }

  NSString *fileName = LyricsShareFilename(self.song.title, self.song.artist);
  NSURL *fileURL = [shareDirectoryURL URLByAppendingPathComponent:fileName isDirectory:NO];

  // Write the lyrics before handing the file URL to AppKit.
  BOOL success = [content writeToURL:fileURL
                          atomically:YES
                            encoding:NSUTF8StringEncoding
                               error:&error];
  
  // return nothing if failure.
  if (!success) {
      NSLog(@"Failed to write temp file for sharing: %@", error);
      [fileManager removeItemAtURL:shareDirectoryURL error:nil];
      return @[];
  }

  self.pendingTemporaryShareFileURL = fileURL;

  // Return the NSURL/file in the array
  return @[ fileURL ];
}

/* Delete the pending file when the user dismisses the picker without choosing a service. */
- (void)sharingServicePicker:(NSSharingServicePicker *)sharingServicePicker
      didChooseSharingService:(NSSharingService *)service {
  if (service == nil && self.pendingTemporaryShareFileURL != nil) {
    NSURL *fileURL = self.pendingTemporaryShareFileURL;
    NSError *error = nil;
    BOOL removed = [[NSFileManager defaultManager]
        removeItemAtURL:[fileURL URLByDeletingLastPathComponent] error:&error];
    if (removed) {
      NSLog(@"Sharing picker dismissed; deleted temporary share file %@.", fileURL.path);
    } else {
      NSLog(@"Sharing picker dismissed; failed to delete temporary share file %@: %@.",
            fileURL.path, error.localizedDescription);
    }
    self.pendingTemporaryShareFileURL = nil;
  }
}

/* Create and retain a cleanup delegate for the file used by the selected service. */
- (id<NSSharingServiceDelegate>)sharingServicePicker:(NSSharingServicePicker *)sharingServicePicker
                                delegateForSharingService:(NSSharingService *)sharingService {
  NSURL *fileURL = self.pendingTemporaryShareFileURL;
  if (fileURL == nil) return nil;

  LyricsShareCleanupDelegate *cleanupDelegate = [[LyricsShareCleanupDelegate alloc] init];
  cleanupDelegate.fileURL = fileURL;
  __weak LyricsController *weakSelf = self;
  cleanupDelegate.completion = ^(LyricsShareCleanupDelegate *finishedDelegate) {
    LyricsController *strongSelf = weakSelf;
    [strongSelf.activeShareCleanupDelegates removeObject:finishedDelegate];
  };
  if (self.activeShareCleanupDelegates == nil) {
    self.activeShareCleanupDelegates = [NSMutableSet set];
  }
  [self.activeShareCleanupDelegates addObject:cleanupDelegate];
  self.pendingTemporaryShareFileURL = nil;
  return cleanupDelegate;
}

@end
