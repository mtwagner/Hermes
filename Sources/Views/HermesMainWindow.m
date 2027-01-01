//
//  HermesMainWindow.m
//  Hermes
//
//  Created by Nicholas Riley on 9/10/16.
//
//

#import "HermesMainWindow.h"
#import "HermesAppDelegate.h"
#import "Controllers/PlaybackController.h"

static const CGFloat kHermesPanelResizeEdgeWidth = 24.0;

/* Determine whether this fullscreen panel is on the right side of its screen. */
static BOOL HermesPanelIsOnRightSideOfScreen(NSWindow *panel) {
  NSWindow *mainWindow = panel.parentWindow;
  if ((mainWindow.styleMask & NSWindowStyleMaskFullScreen) == 0) return NO;
  NSScreen *screen = mainWindow.screen ?: NSScreen.mainScreen;
  return NSMinX(panel.frame) > NSMidX(screen.frame);
}

@interface HermesWindowBackgroundView : NSView
@end

// Draws the window background using the active appearance, including fullscreen.
@implementation HermesWindowBackgroundView

/* Use the layer update path to set this view's background color. */
- (BOOL)wantsUpdateLayer {
  return YES;
}

/* Tell AppKit that this view paints every pixel in its bounds. */
- (BOOL)isOpaque {
  return YES;
}

/* Set the initial background after the view is attached to its window. */
- (void)awakeFromNib {
  [super awakeFromNib];
  [self updateWindowBackgroundColor];
}

/* Refresh the background when the system changes the view's appearance. */
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self updateWindowBackgroundColor];
}

/* Apply the active appearance color to the layer. */
- (void)updateLayer {
  [self updateWindowBackgroundColor];
}

/* Keep both the content layer and the area around the content on the same color. */
- (void)updateWindowBackgroundColor {
  NSColor *backgroundColor = [self resolvedWindowBackgroundColor];
  self.layer.backgroundColor = backgroundColor.CGColor;
  self.window.backgroundColor = backgroundColor;
}

/* Resolve the standard window color under the current light or dark appearance. */
- (NSColor *)resolvedWindowBackgroundColor {
  __block NSColor *backgroundColor;
  NSAppearance *appearance = NSApp.effectiveAppearance ?: self.effectiveAppearance;
  [appearance performAsCurrentDrawingAppearance:^{
    backgroundColor = NSColor.windowBackgroundColor;
  }];
  return backgroundColor;
}

@end

@implementation HermesMainWindow

/* Enable resizing and set the main window's shared minimum dimensions. */
- (void)awakeFromNib {
  [super awakeFromNib];
  self.delegate = self;
  self.backgroundColor = NSColor.windowBackgroundColor;
  self.contentMinSize = NSMakeSize(HERMES_MAIN_WINDOW_INITIAL_WIDTH,
                                   HERMES_MAIN_WINDOW_INITIAL_HEIGHT);
  if (@available(macOS 11.0, *)) {
    self.titlebarSeparatorStyle = NSTitlebarSeparatorStyleLine;
  }
}

/* Measure the actual toolbar area after the window enters fullscreen. */
- (CGFloat)measuredFullScreenToolbarHeight {
  if (!self.toolbar.visible) return 0.0;
  NSRect screenFrame = (self.screen ?: NSScreen.mainScreen).frame;
  NSRect contentScreenFrame = [self convertRectToScreen:self.contentLayoutRect];
  return MAX(0.0, NSMaxY(screenFrame) - NSMaxY(contentScreenFrame));
}

/* Return the measured toolbar height, with a constant fallback during transition. */
- (CGFloat)fullScreenToolbarHeight {
  if (!self.toolbar.visible) return 0.0;
  if (cachedFullScreenToolbarHeight > 0.0) return cachedFullScreenToolbarHeight;
  CGFloat measuredHeight = [self measuredFullScreenToolbarHeight];
  return measuredHeight > 0.0 ? measuredHeight : HERMES_MAIN_TOOLBAR_HEIGHT;
}

/* Cache the fullscreen toolbar height after AppKit completes its layout passes. */
- (void)windowDidEnterFullScreen:(NSNotification *)notification {
  dispatch_async(dispatch_get_main_queue(), ^{
    dispatch_async(dispatch_get_main_queue(), ^{
      CGFloat measuredHeight = [self measuredFullScreenToolbarHeight];
      if (measuredHeight > 0.0) self->cachedFullScreenToolbarHeight = measuredHeight;
    });
  });
}

/* Clear the fullscreen measurement before the window returns to normal mode. */
- (void)windowDidExitFullScreen:(NSNotification *)notification {
  cachedFullScreenToolbarHeight = 0.0;
}

- (void)sendEvent:(NSEvent *)theEvent {
  if ([theEvent type] == NSEventTypeKeyDown) {

    // don't ever let space bar get through to the field editor so it can be used for play/pause
    if ([[theEvent characters] isEqualToString:@" "] && ([theEvent modifierFlags] & NSEventModifierFlagDeviceIndependentFlagsMask) == 0) {
      [[NSApp mainMenu] performKeyEquivalent:theEvent];
      return;
    }
  }
  [super sendEvent:theEvent];
}

@end

/* Place a windowed panel beside the main window and align it below the toolbar. */
NSPoint HermesPanelOriginForMainWindow(NSWindow *mainWindow, NSSize panelSize, BOOL panelIsOnRight) {
  NSRect mainFrame = mainWindow.frame;
  NSRect visibleFrame = (mainWindow.screen ?: NSScreen.mainScreen).visibleFrame;
  CGFloat toolbarHeight = mainWindow.toolbar.visible ? HERMES_MAIN_TOOLBAR_HEIGHT : 0.0;
  CGFloat titleBarHeight = MAX(0.0, NSHeight(mainFrame) -
      NSHeight(mainWindow.contentView.frame) - toolbarHeight);

  if ((mainWindow.styleMask & NSWindowStyleMaskFullScreen) == 0) {
    CGFloat rightSpace = MAX(0.0, NSMaxX(visibleFrame) -
        (NSMaxX(mainFrame) - HERMES_PANEL_BORDER_WIDTH));
    CGFloat leftSpace = MAX(0.0, NSMinX(mainFrame) - NSMinX(visibleFrame) +
        HERMES_PANEL_BORDER_WIDTH);
    panelIsOnRight = rightSpace >= panelSize.width ||
        (leftSpace < panelSize.width && rightSpace >= leftSpace);
  }

  CGFloat panelX = panelIsOnRight
      ? NSMaxX(mainFrame) - HERMES_PANEL_BORDER_WIDTH
      : NSMinX(mainFrame) - panelSize.width + HERMES_PANEL_BORDER_WIDTH;
  panelX = MAX(NSMinX(visibleFrame),
      MIN(panelX, NSMaxX(visibleFrame) - panelSize.width));

  CGFloat panelY;
  if ((mainWindow.styleMask & NSWindowStyleMaskFullScreen) != 0) {
    NSRect contentScreenFrame = [mainWindow convertRectToScreen:mainWindow.contentLayoutRect];
    panelY = NSMaxY(contentScreenFrame) - panelSize.height;
  } else {
    panelY = NSMaxY(mainFrame) - titleBarHeight - panelSize.height;
  }
  panelY = MAX(NSMinY(visibleFrame),
      MIN(panelY, NSMaxY(visibleFrame) - panelSize.height));
  return NSMakePoint(panelX, panelY);
}

/* Size a fullscreen panel within the space between the screen and album art. */
NSRect HermesFullScreenPanelFrame(NSWindow *mainWindow, NSSize panelSize, BOOL panelIsOnRight) {
  NSRect screenFrame = (mainWindow.screen ?: NSScreen.mainScreen).frame;
  NSRect albumArtFrame = [[HMSAppDelegate playback] albumArtFrameOnScreen];
  if (NSIsEmptyRect(albumArtFrame)) {
    // Fall back to a centered boundary while the album art view is not ready.
    NSRect contentFrame = [mainWindow convertRectToScreen:mainWindow.contentLayoutRect];
    albumArtFrame.origin.x = NSMidX(contentFrame);
    albumArtFrame.size.width = 0.0;
  }
  CGFloat availableWidth = panelIsOnRight
      ? NSMaxX(screenFrame) - NSMaxX(albumArtFrame)
      : NSMinX(albumArtFrame) - NSMinX(screenFrame);
  // Use the full gap when the gap itself is narrower than the windowed minimum.
  panelSize.width = MAX(0.0, availableWidth < HERMES_MAIN_WINDOW_INITIAL_WIDTH
      ? availableWidth : availableWidth / 2.0);
  CGFloat bottomY = NSMinY(screenFrame);
  CGFloat toolbarHeight = mainWindow.toolbar.visible ? HERMES_MAIN_TOOLBAR_HEIGHT : 0.0;
  // Prefer the measured toolbar height when the main window can provide it.
  if ([mainWindow isKindOfClass:[HermesMainWindow class]]) {
    toolbarHeight = [(HermesMainWindow *)mainWindow fullScreenToolbarHeight];
  } else if (mainWindow.toolbar.visible) {
    NSRect contentScreenFrame = [mainWindow convertRectToScreen:mainWindow.contentLayoutRect];
    CGFloat measuredHeight = NSMaxY(screenFrame) - NSMaxY(contentScreenFrame);
    if (measuredHeight > 0.0) toolbarHeight = measuredHeight;
  }
  CGFloat topY = MAX(bottomY, NSMaxY(screenFrame) - toolbarHeight);
  // Anchor each panel at its outside screen edge.
  CGFloat panelX = panelIsOnRight
      ? NSMaxX(screenFrame) - panelSize.width
      : NSMinX(screenFrame);
  return NSMakeRect(panelX, bottomY, panelSize.width, topY - bottomY);
}

/* Select the appropriate frame calculation for the current window mode. */
NSRect HermesPanelFrameForMainWindow(NSWindow *mainWindow, NSSize panelSize, BOOL panelIsOnRight) {
  if ((mainWindow.styleMask & NSWindowStyleMaskFullScreen) != 0) {
    return HermesFullScreenPanelFrame(mainWindow, panelSize, panelIsOnRight);
  }

  NSRect mainFrame = mainWindow.frame;
  CGFloat toolbarHeight = mainWindow.toolbar.visible ? HERMES_MAIN_TOOLBAR_HEIGHT : 0.0;
  CGFloat titleBarHeight = MAX(0.0, NSHeight(mainFrame) -
      NSHeight(mainWindow.contentView.frame) - toolbarHeight);
  panelSize.height = MAX(0.0, NSHeight(mainFrame) - 2.0 * titleBarHeight);

  NSRect panelFrame;
  panelFrame.origin = HermesPanelOriginForMainWindow(mainWindow, panelSize, panelIsOnRight);
  panelFrame.size = panelSize;
  return panelFrame;
}

@interface HermesPanelContentView : NSView
@end

/* Show the resize cursor only for windowed panels, which support manual resizing. */
@implementation HermesPanelContentView

/* Add a resize cursor at the panel's right edge while it is windowed. */
- (void)resetCursorRects {
  [super resetCursorRects];
  // Fullscreen widths come from the album art, so show no resize cursor.
  if ((self.window.parentWindow.styleMask & NSWindowStyleMaskFullScreen) != 0) return;
  [self addCursorRect:NSMakeRect(NSWidth(self.bounds) - kHermesPanelResizeEdgeWidth,
                                0.0, kHermesPanelResizeEdgeWidth,
                                NSHeight(self.bounds))
               cursor:NSCursor.resizeLeftRightCursor];
}

@end

@implementation HermesPanel

- (BOOL)canBecomeKeyWindow {
  return YES;
}

/* Resize windowed side panels from the right edge and preserve panel dragging. */
- (void)sendEvent:(NSEvent *)event {
  BOOL isSidePanel = (self.styleMask & NSWindowStyleMaskTitled) == 0 &&
      self.parentWindow != nil;
  BOOL isFullScreenSidePanel = isSidePanel &&
      (self.parentWindow.styleMask & NSWindowStyleMaskFullScreen) != 0;
  BOOL fullscreenOnRight = isFullScreenSidePanel && HermesPanelIsOnRightSideOfScreen(self);
  BOOL hitResizeEdge = fullscreenOnRight
      ? event.locationInWindow.x <= kHermesPanelResizeEdgeWidth
      : event.locationInWindow.x >= NSWidth(self.contentView.bounds) - kHermesPanelResizeEdgeWidth;
  // Keep the fullscreen inner edge inert; fullscreen panels cannot be resized or dragged.
  if (isFullScreenSidePanel && event.type == NSEventTypeLeftMouseDown && hitResizeEdge) {
    return;
  } else if (isSidePanel && !isFullScreenSidePanel &&
      event.type == NSEventTypeLeftMouseDown && hitResizeEdge) {
    resizingPanelEdge = YES;
    dragStartScreenLocation = NSEvent.mouseLocation;
    panelStartWidth = NSWidth(self.frame);
    return;
  } else if (event.type == NSEventTypeLeftMouseDragged && resizingPanelEdge) {
    NSRect frame = self.frame;
    CGFloat deltaX = NSEvent.mouseLocation.x - dragStartScreenLocation.x;
    frame.size.width = MAX(HERMES_MAIN_WINDOW_INITIAL_WIDTH, panelStartWidth + deltaX);
    [self setFrame:frame display:YES];
    return;
  } else if (event.type == NSEventTypeLeftMouseUp && resizingPanelEdge) {
    resizingPanelEdge = NO;
    return;
  } else if (!isFullScreenSidePanel && event.type == NSEventTypeLeftMouseDown &&
             self.parentWindow != nil) {
    NSPoint contentPoint = [self.contentView convertPoint:event.locationInWindow
                                                 fromView:nil];
    if ([self.contentView hitTest:contentPoint] == self.contentView) {
      draggingParentWindow = YES;
      dragStartScreenLocation = NSEvent.mouseLocation;
      parentStartOrigin = self.parentWindow.frame.origin;
      return;
    }
  } else if (event.type == NSEventTypeLeftMouseDragged &&
             draggingParentWindow) {
    NSPoint currentLocation = NSEvent.mouseLocation;
    NSPoint origin = NSMakePoint(
        parentStartOrigin.x + currentLocation.x - dragStartScreenLocation.x,
        parentStartOrigin.y + currentLocation.y - dragStartScreenLocation.y);
    [self.parentWindow setFrameOrigin:origin];
    return;
  } else if (event.type == NSEventTypeLeftMouseUp && draggingParentWindow) {
    draggingParentWindow = NO;
    return;
  }

  [super sendEvent:event];
}



@end
