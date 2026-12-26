#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

// Optional WebKit system appearance SPI. The editor stylesheet provides
// a standard backdrop when the installed WebKit lacks the material.
@interface WKWebView (BuilderSystemAppearance)
- (void)_setUseSystemAppearance:(BOOL)enabled;
@end

@interface BuilderTitleBackdrop : NSView
@end
@implementation BuilderTitleBackdrop
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

// The underlying WebKit buttons keep keyboard focus and receive the drag gestures.
@interface BuilderHotbarContent : NSView
@property (copy) NSArray *items;
@property (strong) NSDictionary<NSString *,NSImage *> *images;
- (void)updateItems:(NSArray *)items;
@end

@implementation BuilderHotbarContent
- (BOOL)isFlipped { return YES; }
- (void)updateItems:(NSArray *)items {
    if ([self.items isEqual:items]) return;
    NSMutableDictionary *images = [NSMutableDictionary dictionary];
    for (NSDictionary *item in items) {
        NSString *png = item[@"image"];
        if (!png.length) continue;
        NSImage *image = self.images[png];
        if (!image) {
            NSData *data = [[NSData alloc] initWithBase64EncodedString:png options:0];
            if (data) image = [[NSImage alloc] initWithData:data];
        }
        if (image) images[png] = image;
    }
    self.images = images; self.items = items;
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirtyRect {
    for (NSDictionary *item in self.items) {
        NSRect slot = NSMakeRect([item[@"x"] doubleValue],[item[@"y"] doubleValue],
                                 [item[@"w"] doubleValue],[item[@"h"] doubleValue]);
        BOOL active = [item[@"active"] boolValue], over = [item[@"over"] boolValue];
        if (active || over) {
            [(active ? NSColor.controlAccentColor : NSColor.selectedContentBackgroundColor) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(slot,1,1)] fill];
        }
        BOOL add = [item[@"add"] boolValue];
        NSImage *image = self.images[item[@"image"]];
        if (add || !image) {
            NSImage *symbol = [NSImage imageWithSystemSymbolName:add ? @"plus" : @"questionmark" accessibilityDescription:nil];
            NSColor *tint = active ? NSColor.whiteColor : NSColor.labelColor;
            image = [symbol imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[tint]]];
        }
        CGFloat size = round(NSWidth(slot) * (add ? .42 : .73));
        NSRect rect = NSMakeRect(round(NSMidX(slot)-size/2), round(NSMidY(slot)-size/2), size,size);
        [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
}
@end

@interface BuilderToolButton : NSButton
@property BOOL toolSelected;
@end

@implementation BuilderToolButton
- (NSRect)indicatorRect {
    CGFloat diameter = MIN(30.0, MIN(NSWidth(self.bounds), NSHeight(self.bounds)));
    return NSMakeRect(round(NSMidX(self.bounds) - diameter / 2), round(NSMidY(self.bounds) - diameter / 2), diameter, diameter);
}
- (void)drawRect:(NSRect)dirtyRect {
    NSRect circle = [self indicatorRect];
    if (self.toolSelected || self.cell.isHighlighted) {
        [(self.toolSelected ? NSColor.controlAccentColor : NSColor.quaternaryLabelColor) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:circle] fill];
    }
    NSColor *tint = !self.enabled ? NSColor.disabledControlTextColor : self.toolSelected ? NSColor.whiteColor : NSColor.labelColor;
    NSImageSymbolConfiguration *size = [NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightMedium];
    NSImageSymbolConfiguration *color = [NSImageSymbolConfiguration configurationWithPaletteColors:@[tint]];
    NSImage *symbol = [self.image imageWithSymbolConfiguration:[size configurationByApplyingConfiguration:color]];
    NSSize dimensions = symbol.size;
    NSRect rect = NSMakeRect(round(NSMidX(circle) - dimensions.width / 2), round(NSMidY(circle) - dimensions.height / 2), dimensions.width, dimensions.height);
    [symbol drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
- (NSRect)focusRingMaskBounds { return self.indicatorRect; }
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithOvalInRect:self.indicatorRect] fill]; }
@end

@interface BuilderStudio : NSObject <NSToolbarDelegate, WKScriptMessageHandler>
@property (weak) WKWebView *web;
@property (weak) NSWindow *window;
@property (strong) NSView *dock;
@property (strong) NSView *titleBackdrop;
@property (strong) BuilderTitleBackdrop *hotbar;
@property (strong) BuilderHotbarContent *hotbarContent;
@property (strong) NSView *hotbarMaterial;
@property BOOL hotbarReady;
@property (strong) NSStackView *toolStack;
@property (strong) NSMenu *panelMenu;
@property (strong) NSMenu *views;
@property (strong) NSMenu *edits;
@property (strong) NSMenu *recording;
@property (strong) NSMenuItem *keyboardHelp;
@property (copy) NSDictionary *toolbarState;
@property (strong) NSMenuItem *menuRoot;
@property (strong) NSMenu *exports;
@property (strong) NSMenu *fileMenu;
@property (copy) NSArray<NSMenuItem *> *projectItems;
@property (copy) NSArray *menuState;
@property (copy) NSArray *tools;
@end

@implementation BuilderStudio

- (void)send:(NSString *)command {
    if (!command) return;
    [self.web callAsyncJavaScript:@"window.dispatchEvent(new CustomEvent('studio-command',{detail:command}))"
                       arguments:@{@"command":command} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
}
- (void)performAction:(id)sender {
    NSString *command = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : [sender itemIdentifier];
    [self send:command];
}
- (void)useTool:(NSButton *)button {
    [self send:button.identifier];
}
- (BOOL)validateToolbarItem:(NSToolbarItem *)item {
    NSDictionary *row = self.toolbarState[item.itemIdentifier];
    return row ? [row[@"enabled"] boolValue] : YES;
}
- (void)syncContentInset {
    NSRect usable = [self.web convertRect:self.window.contentLayoutRect fromView:nil];
    CGFloat top = self.web.isFlipped ? NSMinY(usable) - NSMinY(self.web.bounds)
                                    : NSMaxY(self.web.bounds) - NSMaxY(usable);
    top = MAX(0, ceil(top));
    NSRect bounds = self.web.bounds;
    NSRect strip = NSMakeRect(NSMinX(bounds), self.web.isFlipped ? NSMinY(bounds) : NSMaxY(bounds) - top, NSWidth(bounds), top);
    NSRect frame = [self.web convertRect:strip toView:self.titleBackdrop.superview];
    if (NSEqualRects(self.titleBackdrop.frame, frame)) return;
    self.titleBackdrop.frame = frame;
    [self.web callAsyncJavaScript:@"document.documentElement.style.setProperty('--title-inset', top + 'px')"
                       arguments:@{@"top":@(top)} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
}
- (void)windowGeometryChanged:(NSNotification *)note {
    [self syncContentInset];
}
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[@"panel-display", @"canvas-view", NSToolbarFlexibleSpaceItemIdentifier,
             @"edit-history", NSToolbarSpaceItemIdentifier, @"mcp-status", @"export"];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return [[self toolbarDefaultItemIdentifiers:toolbar] arrayByAddingObjectsFromArray:@[
        @"project-new", @"project-open", @"project-save", @"pack-manager", @"help",
        @"views", @"frame", @"grid-toggle", @"edits", @"recording"
    ]];
}
- (void)updateCommandItem:(NSToolbarItem *)item {
    NSDictionary *row = self.toolbarState[item.itemIdentifier];
    if (!row) return;
    item.enabled = [row[@"enabled"] boolValue];
    BOOL active = [row[@"selected"] boolValue];
    if ([item.itemIdentifier isEqual:@"grid-toggle"]) item.toolTip = active ? @"隐藏网格" : @"显示网格";
    if ([item.itemIdentifier isEqual:@"recording"]) {
        item.image = [NSImage imageWithSystemSymbolName:active ? @"stop.circle" : @"record.circle" accessibilityDescription:item.label];
    }
}
- (NSToolbarItem *)commandItem:(NSString *)key {
    NSDictionary *items = @{
        @"panel-display":@[@"面板显示",@"rectangle.split.3x1"],
        @"views":@[@"视角",@"rotate.3d"], @"edits":@[@"编辑",@"arrow.uturn.backward"],
        @"frame":@[@"聚焦建筑",@"scope"], @"grid-toggle":@[@"显示网格",@"grid"],
        @"recording":@[@"录制与回放",@"record.circle"], @"help":@[@"操作快捷键",@"command"],
        @"project-open":@[@"打开",@"folder.fill"], @"project-save":@[@"保存",@"tray.and.arrow.down"],
        @"project-new":@[@"新建",@"plus.rectangle"], @"pack-manager":@[@"资源包",@"shippingbox.fill"],
        @"mcp-status":@[@"MCP 设置",@"point.3.filled.connected.trianglepath.dotted"], @"export":@[@"导出",@"square.and.arrow.up.on.square"]
    };
    NSArray *entry = items[key];
    if (!entry) return nil;
    NSToolbarItem *item;
    NSMenu *menu = (@{@"panel-display":self.panelMenu, @"export":self.exports, @"views":self.views, @"edits":self.edits, @"recording":self.recording})[key];
    if (menu) {
        NSMenuToolbarItem *popup = [[NSMenuToolbarItem alloc] initWithItemIdentifier:key];
        popup.menu = menu;
        item = popup;
    } else {
        item = [[NSToolbarItem alloc] initWithItemIdentifier:key];
        item.target = self;
        item.action = @selector(performAction:);
    }
    if ([key isEqual:@"panel-display"]) item.navigational = YES;
    item.label = entry[0];
    item.bordered = YES;
    item.toolTip = entry[0];
    item.paletteLabel = entry[0];
    item.image = [NSImage imageWithSystemSymbolName:entry[1] accessibilityDescription:entry[0]];
    [self updateCommandItem:item];
    return item;
}
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)key willBeInsertedIntoToolbar:(BOOL)inserted {
    NSDictionary *groups = @{
        @"canvas-view": @[@"画布视图", @"views", @"frame", @"grid-toggle"],
        @"edit-history": @[@"编辑与回放", @"edits", @"recording"]
    };
    NSArray<NSString *> *members = groups[key];
    if (!members) return [self commandItem:key];
    NSToolbarItemGroup *group = [[NSToolbarItemGroup alloc] initWithItemIdentifier:key];
    group.label = members.firstObject;
    group.paletteLabel = group.label;
    group.selectionMode = NSToolbarItemGroupSelectionModeMomentary;
    group.controlRepresentation = NSToolbarItemGroupControlRepresentationExpanded;
    NSMutableArray *items = [NSMutableArray array];
    for (NSUInteger i = 1; i < members.count; i++) [items addObject:[self commandItem:members[i]]];
    group.subitems = items;
    group.bordered = YES;
    return group;
}
- (void)attachToWeb:(WKWebView *)web window:(NSWindow *)window {
    self.web = web;
    self.window = window;
    if (@available(macOS 26.0, *)) {
        if ([web respondsToSelector:@selector(_setUseSystemAppearance:)]) [web _setUseSystemAppearance:YES];
    }
    self.exports = [[NSMenu alloc] initWithTitle:@"导出"];
    self.exports.autoenablesItems = NO;
    self.panelMenu = [[NSMenu alloc] initWithTitle:@"面板显示"];
    self.views = [[NSMenu alloc] initWithTitle:@"视角"];
    self.edits = [[NSMenu alloc] initWithTitle:@"编辑"];
    self.recording = [[NSMenu alloc] initWithTitle:@"录制与回放"];
    self.keyboardHelp = [[NSMenuItem alloc] initWithTitle:@"操作快捷键…" action:@selector(performAction:) keyEquivalent:@""];
    self.keyboardHelp.target = self;
    self.keyboardHelp.representedObject = @"help";
    self.keyboardHelp.image = [NSImage imageWithSystemSymbolName:@"command" accessibilityDescription:nil];
    [NSApp.helpMenu addItem:self.keyboardHelp];
    self.menuRoot = [[NSMenuItem alloc] initWithTitle:@"建筑" action:nil keyEquivalent:@""];
    self.menuRoot.submenu = [[NSMenu alloc] initWithTitle:@"建筑"];
    NSMenu *main = NSApp.mainMenu;
    for (NSMenuItem *group in main.itemArray) {
        for (NSMenuItem *item in group.submenu.itemArray) {
            if (item.action == @selector(performClose:) || [item.keyEquivalent.lowercaseString isEqual:@"w"]) {
                self.fileMenu = group.submenu;
                item.keyEquivalentModifierMask |= NSEventModifierFlagShift;
                break;
            }
        }
        if (self.fileMenu) break;
    }
    [main insertItem:self.menuRoot atIndex:MIN(3, main.numberOfItems)];
    NSToolbar *bar = [[NSToolbar alloc] initWithIdentifier:@"BuilderWorkspaceToolbar"];
    bar.delegate = self;
    bar.displayMode = NSToolbarDisplayModeIconOnly;
    bar.allowsUserCustomization = YES;
    bar.autosavesConfiguration = YES;
    window.styleMask |= NSWindowStyleMaskFullSizeContentView;
    window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    window.toolbarStyle = NSWindowToolbarStyleUnified;
    window.titlebarAppearsTransparent = YES;
    window.toolbar = bar;
    self.titleBackdrop = [[BuilderTitleBackdrop alloc] initWithFrame:NSZeroRect];
    NSView *material;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSZeroRect];
        glass.cornerRadius = 0;
        material = glass;
    } else {
        NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
        blur.material = NSVisualEffectMaterialTitlebar;
        blur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        material = blur;
    }
    material.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.titleBackdrop addSubview:material];
    [self.titleBackdrop setAccessibilityElement:NO];
    [web.superview addSubview:self.titleBackdrop positioned:NSWindowAbove relativeTo:web];
    for (NSNotificationName name in @[NSWindowDidUpdateNotification, NSWindowDidResizeNotification, NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowGeometryChanged:) name:name object:window];
    }
    [self syncContentInset];

    self.toolStack = [NSStackView stackViewWithViews:@[]];
    self.toolStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.toolStack.alignment = NSLayoutAttributeCenterX;
    self.toolStack.spacing = 2;
    self.toolStack.edgeInsets = NSEdgeInsetsMake(5, 5, 5, 5);
    [self.toolStack setAccessibilityElement:YES];
    [self.toolStack setAccessibilityRole:NSAccessibilityGroupRole];
    [self.toolStack setAccessibilityLabel:@"建筑工具"];
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSZeroRect];
        glass.cornerRadius = 21;
        glass.contentView = self.toolStack;
        self.dock = glass;
    } else {
        NSVisualEffectView *panel = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
        panel.material = NSVisualEffectMaterialPopover;
        panel.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        panel.wantsLayer = YES;
        panel.layer.cornerRadius = 21;
        panel.layer.masksToBounds = YES;
        self.toolStack.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [panel addSubview:self.toolStack];
        self.dock = panel;
    }
    self.dock.hidden = YES;
    [web.superview addSubview:self.dock positioned:NSWindowAbove relativeTo:web];
    self.hotbar = [[BuilderTitleBackdrop alloc] initWithFrame:NSZeroRect];
    self.hotbar.hidden = YES;
    [self.hotbar setAccessibilityElement:NO];
    self.hotbarContent = [[BuilderHotbarContent alloc] initWithFrame:NSZeroRect];
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSZeroRect];
        glass.contentView = self.hotbarContent;
        self.hotbarMaterial = glass;
    } else {
        NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
        effect.material = NSVisualEffectMaterialPopover;
        effect.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        effect.wantsLayer = YES; effect.layer.masksToBounds = YES;
        self.hotbarContent.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [effect addSubview:self.hotbarContent];
        self.hotbarMaterial = effect;
    }
    self.hotbarMaterial.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.hotbar addSubview:self.hotbarMaterial];
    [web.superview addSubview:self.hotbar positioned:NSWindowAbove relativeTo:web];
    [web.configuration.userContentController addScriptMessageHandler:self name:@"builderStudio"];
}
- (void)updateHotbar:(NSDictionary *)bar {
    NSArray *r = bar[@"rect"], *items = bar[@"items"];
    if (r.count != 4 || items.count > 10) { self.hotbar.hidden = YES; return; }
    CGFloat y=[r[1] doubleValue], h=[r[3] doubleValue];
    NSRect rect = NSMakeRect([r[0] doubleValue],self.web.isFlipped ? y : NSHeight(self.web.bounds)-y-h,[r[2] doubleValue],h);
    self.hotbar.frame = [self.web convertRect:rect toView:self.hotbar.superview];
    self.hotbarMaterial.frame = self.hotbar.bounds;
    if (@available(macOS 26.0, *)) {
        ((NSGlassEffectView *)self.hotbarMaterial).cornerRadius = h/2;
    } else { self.hotbarMaterial.layer.cornerRadius = h/2; }
    [self.hotbarContent updateItems:items];
    self.hotbar.hidden = ![bar[@"show"] boolValue] || h <= 0;
    if (!self.hotbarReady) {
        self.hotbarReady = YES;
        [self.web evaluateJavaScript:@"window.dispatchEvent(new Event('studio-hotbar-native'))" completionHandler:nil];
    }
}
- (void)fillMenu:(NSMenu *)menu rows:(NSArray *)rows {
    [menu removeAllItems];
    menu.autoenablesItems = NO;
    for (NSDictionary *row in rows) {
        if ([row[@"separator"] boolValue]) { [menu addItem:NSMenuItem.separatorItem]; continue; }
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:row[@"title"] action:@selector(performAction:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = row[@"id"];
        item.enabled = [row[@"enabled"] boolValue];
        item.state = [row[@"checked"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        NSString *symbol = row[@"symbol"];
        if (symbol.length) item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
        [menu addItem:item];
    }
}
- (void)fillToolbarMenu:(NSMenu *)menu rows:(NSArray *)rows {
    [self fillMenu:menu rows:rows];
    // A grouped toolbar pull-down reserves its first item for the button title.
    NSMenuItem *title = [[NSMenuItem alloc] initWithTitle:menu.title action:nil keyEquivalent:@""];
    title.hidden = YES;
    [menu insertItem:title atIndex:0];
}
- (void)updateMenus:(NSArray *)groups {
    if ([self.menuState isEqual:groups]) return;
    self.menuState = groups;
    NSMenu *root = self.menuRoot.submenu;
    [root removeAllItems];
    for (NSDictionary *group in groups) {
        NSMenuItem *entry = [[NSMenuItem alloc] initWithTitle:group[@"name"] action:nil keyEquivalent:@""];
        entry.submenu = [[NSMenu alloc] initWithTitle:entry.title];
        [self fillMenu:entry.submenu rows:group[@"items"]];
        if ([entry.title isEqual:@"文件"] && self.fileMenu) {
            for (NSMenuItem *item in self.projectItems) [self.fileMenu removeItem:item];
            NSMutableArray *items = [entry.submenu.itemArray mutableCopy];
            [entry.submenu removeAllItems];
            [items addObject:NSMenuItem.separatorItem];
            self.projectItems = items;
            NSDictionary *shortcuts = @{@"project-new":@"n", @"project-open":@"o", @"project-save":@"s", @"project-settings":@",", @"project-close":@"w"};
            for (NSMenuItem *item in items.reverseObjectEnumerator) {
                if (!item.separatorItem) item.keyEquivalent = shortcuts[item.representedObject] ?: @"";
                [self.fileMenu insertItem:item atIndex:0];
            }
            continue;
        }
        [root addItem:entry];
        NSArray *items = group[@"items"];
        if ([entry.title isEqual:@"导出"]) [self fillMenu:self.exports rows:items];
        if ([entry.title isEqual:@"编辑"]) [self fillToolbarMenu:self.edits rows:items];
        if ([entry.title isEqual:@"面板显示"]) [self fillToolbarMenu:self.panelMenu rows:items];
        if ([entry.title isEqual:@"视角"]) [self fillToolbarMenu:self.views rows:items];
        if ([entry.title isEqual:@"工具"]) {
            NSMutableArray *record = [NSMutableArray array];
            for (NSDictionary *row in items) {
                if ([@[@"record-edits", @"replay-edits"] containsObject:row[@"id"] ?: @""]) [record addObject:row];
            }
            [self fillToolbarMenu:self.recording rows:record];
        }
    }
}
- (void)sendSymbolImages:(NSArray<NSString *> *)names {
    if (![names isKindOfClass:NSArray.class] || names.count > 128) return;
    NSMutableDictionary *images = [NSMutableDictionary dictionary];
    NSImageSymbolConfiguration *config = [NSImageSymbolConfiguration configurationWithPointSize:48 weight:NSFontWeightRegular];
    for (NSString *name in names) {
        if (![name isKindOfClass:NSString.class] || !name.length) continue;
        NSImage *symbol = [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil] imageWithSymbolConfiguration:config];
        if (!symbol || !symbol.size.width || !symbol.size.height) continue;
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:64 pixelsHigh:64 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        CGFloat scale = 64.0 / MAX(symbol.size.width, symbol.size.height);
        NSSize size = NSMakeSize(symbol.size.width * scale, symbol.size.height * scale);
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
        [symbol drawInRect:NSMakeRect((64-size.width)/2, (64-size.height)/2, size.width, size.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
        [NSGraphicsContext restoreGraphicsState];
        NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (png) images[name] = [png base64EncodedStringWithOptions:0];
    }
    [self.web callAsyncJavaScript:@"window.dispatchEvent(new CustomEvent('studio-symbol-images',{detail:images}))"
                       arguments:@{@"images":images} inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *state = message.body;
    if ([state[@"type"] isEqual:@"symbols"]) {
        [self sendSymbolImages:state[@"names"]];
        return;
    }
    if ([state[@"type"] isEqual:@"export"]) {
        NSPoint point = NSMakePoint(NSWidth(self.web.bounds) - 80, self.web.isFlipped ? 4 : NSHeight(self.web.bounds) - 4);
        [self.exports popUpMenuPositioningItem:nil atLocation:point inView:self.web];
        return;
    }
    if (![state[@"type"] isEqual:@"state"]) return;
    [self updateHotbar:state[@"hotbar"]];
    self.window.title = state[@"title"];
    self.window.documentEdited = [state[@"dirty"] boolValue];
    [self updateMenus:state[@"menus"]];
    NSArray *tools = state[@"tools"];
    if (![self.toolbarState isEqual:state[@"toolbar"]]) {
        self.toolbarState = state[@"toolbar"];
        for (NSToolbarItem *item in self.window.toolbar.items) {
            if ([item isKindOfClass:NSToolbarItemGroup.class]) {
                for (NSToolbarItem *member in ((NSToolbarItemGroup *)item).subitems) [self updateCommandItem:member];
            } else [self updateCommandItem:item];
        }
        [self.window.toolbar validateVisibleItems];
    }
    if (![self.tools isEqual:tools]) {
        self.tools = tools;
        if (!self.toolStack.arrangedSubviews.count) {
            for (NSDictionary *tool in tools) {
                NSString *key = tool[@"id"];
                NSImage *image = [NSImage imageWithSystemSymbolName:tool[@"symbol"] accessibilityDescription:tool[@"title"]];
                BuilderToolButton *button = [[BuilderToolButton alloc] initWithFrame:NSMakeRect(0,0,32,32)];
                button.title = @"";
                button.image = image;
                button.target = self;
                button.action = @selector(useTool:);
                button.identifier = key;
                button.bordered = NO;
                button.focusRingType = NSFocusRingTypeExterior;
                [button setAccessibilityLabel:tool[@"title"]];
                button.toolTip = tool[@"hint"];
                [self.toolStack addArrangedSubview:button];
                [NSLayoutConstraint activateConstraints:@[[button.widthAnchor constraintEqualToConstant:32], [button.heightAnchor constraintEqualToConstant:32]]];
                if ([key isEqual:@"box"] || [key isEqual:@"fill"]) [self.toolStack setCustomSpacing:7 afterView:button];
            }
        }
        for (NSUInteger i = 0; i < tools.count; i++) {
            BuilderToolButton *button = (BuilderToolButton *)self.toolStack.arrangedSubviews[i];
            BOOL active = [tools[i][@"selected"] boolValue];
            button.enabled = [tools[i][@"enabled"] boolValue];
            [button setAccessibilityValue:@(active)];
            button.toolSelected = active;
            button.needsDisplay = YES;
        }
    }
    self.dock.hidden = ![state[@"showDock"] boolValue];
    NSArray *r = state[@"rect"];
    if (r.count == 4) {
        CGFloat y = [r[1] doubleValue], h = [r[3] doubleValue];
        NSRect rect = NSMakeRect([r[0] doubleValue], self.web.isFlipped ? y : NSHeight(self.web.bounds) - y - h, [r[2] doubleValue], h);
        self.dock.frame = [self.web convertRect:rect toView:self.dock.superview];
    }
}
@end

void builder_attach_workspace(void *rawWeb, void *rawWindow) {
    WKWebView *web = (__bridge WKWebView *)rawWeb;
    NSWindow *window = (__bridge NSWindow *)rawWindow;
    static char key;
    if (!objc_getAssociatedObject(web, &key)) {
        BuilderStudio *studio = [[BuilderStudio alloc] init];
        [studio attachToWeb:web window:window];
        objc_setAssociatedObject(web, &key, studio, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [web evaluateJavaScript:@"window.dispatchEvent(new Event('studio-ready'))" completionHandler:nil];
}
