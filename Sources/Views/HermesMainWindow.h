//
//  HermesMainWindow.h
//  Hermes
//
//  Created by Nicholas Riley on 9/10/16.
//
//

#import <Cocoa/Cocoa.h>

// Shared starting size and minimum width for the main window and side panels.
#define HERMES_MAIN_WINDOW_INITIAL_WIDTH 240.0
#define HERMES_MAIN_WINDOW_INITIAL_HEIGHT 311.0
// Estimates the windowed toolbar height and is the fullscreen measurement fallback.
#define HERMES_MAIN_TOOLBAR_HEIGHT 33.0
#define HERMES_PANEL_BORDER_WIDTH 3.0

NSPoint HermesPanelOriginForMainWindow(NSWindow *mainWindow, NSSize panelSize, BOOL panelIsOnRight);
NSRect HermesFullScreenPanelFrame(NSWindow *mainWindow, NSSize panelSize, BOOL panelIsOnRight);
NSRect HermesPanelFrameForMainWindow(NSWindow *mainWindow, NSSize panelSize, BOOL panelIsOnRight);

@interface HermesMainWindow : NSWindow <NSWindowDelegate> {
  // Cached after fullscreen layout settles, since the toolbar height can differ.
  CGFloat cachedFullScreenToolbarHeight;
}

- (CGFloat)fullScreenToolbarHeight;

@end

@interface HermesPanel : NSPanel {
  BOOL draggingParentWindow;
  // State captured while dragging a panel resize edge.
  BOOL resizingPanelEdge;
  NSPoint dragStartScreenLocation;
  NSPoint parentStartOrigin;
  CGFloat panelStartWidth;
}

@end
