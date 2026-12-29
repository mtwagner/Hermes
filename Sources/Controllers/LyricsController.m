//
//  LyricsController.m
//  Hermes
//
//  Created by mtwagner on 11/13/26.
//

#import "LyricsController.h"
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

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

  // create a temporary file URL
  NSString *tempDir = NSTemporaryDirectory();
  NSString *fileName = [NSString stringWithFormat:@"%@ by %@.txt", self.song.title, self.song.artist];

  // Be mindful of bad characters in filenames.
  NSCharacterSet *illegalChars = [NSCharacterSet characterSetWithCharactersInString:@"/:"];
  fileName = [[fileName componentsSeparatedByCharactersInSet:illegalChars] componentsJoinedByString:@" "];
  NSString *filePath = [tempDir stringByAppendingPathComponent:fileName];
  NSURL *fileURL = [NSURL fileURLWithPath:filePath];

  // write the string to disk
  NSError *error = nil;
  BOOL success = [content writeToURL:fileURL
                          atomically:YES
                            encoding:NSUTF8StringEncoding
                               error:&error];
  
  // return nothing if failure.
  if (!success) {
      NSLog(@"Failed to write temp file for sharing: %@", error);
      return @[];
  }

  // Return the NSURL/file in the array
  return @[ fileURL ];
}

@end
