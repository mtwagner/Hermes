//
//  LyricsController.h
//  Hermes
//
//  Created by mtwagner on 11/13/26.
//

@interface LyricsController : NSObject <NSWindowDelegate, NSSharingServicePickerToolbarItemDelegate> {
  IBOutlet NSTextView *lyrics;
  IBOutlet NSPanel *lyricsPanel;
}

@property Song *song;
@property (weak) IBOutlet NSSharingServicePickerToolbarItem *shareToolbarItem;

- (void) populateLyricsPanel:(Song*) song;
- (void) showLyricsPanel;
- (IBAction) saveLyrics:(id)sender;

@end
