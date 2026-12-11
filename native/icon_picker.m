#import "settings.h"
#import "fonts.h"
#import <CoreText/CoreText.h>

@interface BBIconButton : NSButton
@end
@implementation BBIconButton
- (BOOL)accessibilityPerformPress {
    if (!self.enabled) return NO;
    [self performClick:nil]; return YES;
}
@end

@interface BBIconCell : NSCollectionViewItem
@property NSButton *button;
@end
@implementation BBIconCell
- (void)loadView {
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0,0,64,64)];
    self.view.wantsLayer = YES; self.view.layer.cornerRadius = 8;
    self.button = [[BBIconButton alloc] initWithFrame:self.view.bounds]; self.button.bordered = NO;
    [self.button setButtonType:NSButtonTypeToggle]; self.button.imageScaling = NSImageScaleProportionallyDown;
    self.button.focusRingType = NSFocusRingTypeExterior;
    [self.view addSubview:self.button];
}
- (void)setSelected:(BOOL)selected {
    [super setSelected:selected]; self.button.state = selected ? NSControlStateValueOn : NSControlStateValueOff;
    self.view.layer.backgroundColor = (selected ? [NSColor.controlAccentColor colorWithAlphaComponent:0.22] : NSColor.clearColor).CGColor;
}
@end

@interface BBFontHelp : NSObject
@property NSPopover *popover;
@end
@implementation BBFontHelp
- (void)open:(NSButton *)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:sender.tag == 1 ? @"https://www.nerdfonts.com/font-downloads" : @"https://www.nerdfonts.com/cheat-sheet"]];
}
@end
static BBFontHelp *fontHelp;
NSPopover *bb_font_help(NSButton *sender) {
    if (!fontHelp) fontHelp = [BBFontHelp new];
    if (fontHelp.popover.shown) { [fontHelp.popover close]; return fontHelp.popover; }
    NSStackView *content = [NSStackView new]; content.orientation = NSUserInterfaceLayoutOrientationVertical;
    content.alignment = NSLayoutAttributeLeading; content.spacing = 12; content.edgeInsets = NSEdgeInsetsMake(16,16,16,16);
    [content.widthAnchor constraintEqualToConstant:360].active = YES;
    for (NSString *text in @[@"Using Nerd Fonts", @"Barbar doesn’t include or install fonts.", @"1. Download a Nerd Font and open its .ttf or .otf file in Font Book to install it.", @"2. Reopen the icon picker and choose your installed font. Picking a glyph sets the icon font for you.", @"Browse the glyphs or filter by Unicode code, such as F120. Find Icons opens a guide with searchable names."]) {
        NSTextField *label = [NSTextField wrappingLabelWithString:text]; label.font = [NSFont systemFontOfSize:12];
        [label.widthAnchor constraintEqualToConstant:328].active = YES; [content addArrangedSubview:label];
    }
    NSStackView *links = [NSStackView new]; links.orientation = NSUserInterfaceLayoutOrientationHorizontal; links.spacing = 8;
    for (NSString *title in @[@"Get Nerd Fonts…",@"Find Icons…"]) { NSButton *link = [NSButton buttonWithTitle:title target:fontHelp action:@selector(open:)]; link.tag = links.arrangedSubviews.count + 1; [links addArrangedSubview:link]; }
    [content addArrangedSubview:links]; NSViewController *controller = [NSViewController new]; controller.view = content;
    fontHelp.popover = [NSPopover new]; fontHelp.popover.behavior = NSPopoverBehaviorTransient; fontHelp.popover.contentViewController = controller;
    fontHelp.popover.contentSize = NSMakeSize(360,content.fittingSize.height);
    [fontHelp.popover showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMaxY];
    return fontHelp.popover;
}

@interface BBIconPicker : NSWindowController <NSCollectionViewDataSource, NSCollectionViewDelegate, NSSearchFieldDelegate>
@property NSSearchField *search;
@property NSPopUpButton *source;
@property NSCollectionView *collection;
@property NSTextField *detail;
@property NSButton *use;
@property NSArray<NSString *> *symbols;
@property NSArray<NSDictionary *> *all;
@property NSArray<NSDictionary *> *results;
@property NSDictionary *selection;
@property (copy) void (^selected)(NSString *, NSString *);
@end
static BBIconPicker *iconPicker;

@implementation BBIconPicker
- (instancetype)init {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,620,480) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    window.title = @"Choose an Icon"; window.releasedWhenClosed = NO;
    NSView *root = window.contentView;
    self.source = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(20,428,230,28)]; [self.source addItemWithTitle:@"SF Symbols"];
    for (NSString *font in [NSFontManager.sharedFontManager.availableFontFamilies sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) if ([font localizedCaseInsensitiveContainsString:@"Nerd Font"]) [self.source addItemWithTitle:font];
    self.source.target = self; self.source.action = @selector(sourceChanged:); self.source.accessibilityLabel = @"Icon library"; [root addSubview:self.source];
    NSButton *help = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"info.circle" accessibilityDescription:@"Using Nerd Fonts"] target:self action:@selector(showFontHelp:)];
    help.frame = NSMakeRect(254,430,24,24); help.bordered = NO; help.toolTip = @"Using Nerd Fonts"; [root addSubview:help];
    self.search = [[NSSearchField alloc] initWithFrame:NSMakeRect(284,430,316,26)]; self.search.placeholderString = @"Search symbols"; self.search.delegate = self; self.search.accessibilityLabel = @"Search icons"; [root addSubview:self.search];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20,82,580,330)]; scroll.hasVerticalScroller = YES; scroll.borderType = NSBezelBorder;
    self.collection = [[NSCollectionView alloc] initWithFrame:scroll.bounds]; self.collection.selectable = YES; self.collection.allowsMultipleSelection = NO;
    NSCollectionViewFlowLayout *layout = [NSCollectionViewFlowLayout new]; layout.itemSize = NSMakeSize(64,64); layout.minimumInteritemSpacing = 5; layout.minimumLineSpacing = 5; layout.sectionInset = NSEdgeInsetsMake(8,8,8,8);
    self.collection.collectionViewLayout = layout; self.collection.dataSource = self; self.collection.delegate = self;
    [self.collection registerClass:BBIconCell.class forItemWithIdentifier:@"icon"]; self.collection.accessibilityLabel = @"Available icons"; scroll.documentView = self.collection; [root addSubview:scroll];
    self.detail = [NSTextField wrappingLabelWithString:@""]; self.detail.frame = NSMakeRect(20,16,360,54); self.detail.font = [NSFont systemFontOfSize:11]; self.detail.textColor = NSColor.secondaryLabelColor; [root addSubview:self.detail];
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)]; cancel.frame = NSMakeRect(402,22,88,30); cancel.keyEquivalent = @"\033"; [root addSubview:cancel];
    self.use = [NSButton buttonWithTitle:@"Use Icon" target:self action:@selector(choose:)]; self.use.frame = NSMakeRect(496,22,104,30); self.use.keyEquivalent = @"\r"; [root addSubview:self.use];
    // shortcut: macOS's symbol index is optional; retain common symbols if its location changes.
    NSData *data = [NSData dataWithContentsOfFile:@"/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/symbol_order.plist"];
    id names = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil] : nil;
    NSArray *fallback = [@"gearshape clock calendar cpu memorychip internaldrive wifi bluetooth battery.100 speaker.wave.2 headphones music.note play.fill pause.fill forward.fill backward.fill sun.max moon cloud cloud.rain thermometer globe network display laptopcomputer desktopcomputer keyboard command terminal app square.grid.2x2 folder doc tray envelope bell star heart house person person.2 lock lock.open key checkmark xmark plus minus arrow.up arrow.down arrow.left arrow.right arrow.clockwise bolt leaf power magnifyingglass info.circle questionmark.circle exclamationmark.triangle chart.bar chart.line.uptrend.xyaxis externaldrive opticaldisc printer camera video mic gamecontroller airplane car bicycle location pin flag timer stopwatch hourglass bookmark book lightbulb paintpalette slider.horizontal.3 ellipsis" componentsSeparatedByString:@" "];
    NSMutableArray *valid = [NSMutableArray new];
    for (id name in [names isKindOfClass:NSArray.class] ? names : fallback) if ([name isKindOfClass:NSString.class]) [valid addObject:name];
    if (![valid containsObject:@"bluetooth"]) [valid addObject:@"bluetooth"];
    self.symbols = valid; [self sourceChanged:nil]; return self;
}
- (void)showFontHelp:(NSButton *)sender { bb_font_help(sender); }
- (void)sourceChanged:(id)sender {
    if (sender) self.search.stringValue = @"";
    NSMutableArray *icons = [NSMutableArray new];
    if (self.source.indexOfSelectedItem == 0) {
        for (NSString *name in self.symbols) [icons addObject:@{@"name":name,@"icon":[@"symbol:" stringByAppendingString:name]}];
        self.search.placeholderString = @"Search symbols, e.g. clock";
    } else {
        NSString *family = self.source.titleOfSelectedItem;
        CTFontRef font = CTFontCreateWithName((__bridge CFStringRef)bb_font(family,24).fontName,24,NULL);
        CFCharacterSetRef characters = CTFontCopyCharacterSet(font);
        for (NSArray *range in @[@[@0xe000,@0xf8ff],@[@0xf0000,@0xffffd],@[@0x100000,@0x10fffd]]) {
            for (UTF32Char code = [range[0] unsignedIntValue]; code <= [range[1] unsignedIntValue]; code++) if (CFCharacterSetIsLongCharacterMember(characters,code)) {
                NSString *glyph = [[NSString alloc] initWithBytes:&code length:sizeof(code) encoding:NSUTF32LittleEndianStringEncoding];
                if (glyph) [icons addObject:@{@"name":[NSString stringWithFormat:@"U+%04X",code],@"icon":glyph,@"font":family}];
            }
        }
        CFRelease(characters); CFRelease(font); self.search.placeholderString = @"Filter by code, e.g. F120";
    }
    self.all = icons; [self filter];
}
- (void)controlTextDidChange:(NSNotification *)note { [self filter]; }
- (void)filter {
    NSString *query = [self.search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray *matches = [NSMutableArray new];
    for (NSDictionary *icon in self.all) {
        BOOL match = YES;
        for (NSString *word in [query componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) if (word.length && ![icon[@"name"] localizedCaseInsensitiveContainsString:word]) { match = NO; break; }
        if (match) [matches addObject:icon];
    }
    if (!matches.count && query.length && self.source.indexOfSelectedItem == 0 && bb_symbol(query)) [matches addObject:@{@"name":query,@"icon":[@"symbol:" stringByAppendingString:query]}];
    if (query.length) [matches sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSString *left = [a[@"name"] lowercaseString], *right = [b[@"name"] lowercaseString], *term = query.lowercaseString;
        NSInteger l = [left isEqual:term] ? 0 : [left hasPrefix:term] ? 1 : 2;
        NSInteger r = [right isEqual:term] ? 0 : [right hasPrefix:term] ? 1 : 2;
        return l == r ? [left localizedStandardCompare:right] : l < r ? NSOrderedAscending : NSOrderedDescending;
    }];
    self.results = matches; self.selection = nil; self.use.enabled = NO; self.collection.selectionIndexPaths = [NSSet set]; [self.collection reloadData];
    self.detail.stringValue = matches.count ? [NSString stringWithFormat:@"%lu icons · Select one to preview its name.%@",matches.count,self.source.numberOfItems == 1 ? @" Use ⓘ above for Nerd Font setup." : @""] : @"No matching icons. Try another search or font.";
}
- (NSInteger)collectionView:(NSCollectionView *)collection numberOfItemsInSection:(NSInteger)section { return self.results.count; }
- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collection itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    BBIconCell *cell = [collection makeItemWithIdentifier:@"icon" forIndexPath:path]; NSDictionary *icon = self.results[path.item];
    BOOL symbol = !icon[@"font"];
    cell.button.imagePosition = symbol ? NSImageOnly : NSNoImage;
    NSImage *image = symbol ? bb_symbol(icon[@"name"]) : nil;
    cell.button.image = [image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:24 weight:NSFontWeightRegular]] ?: image;
    cell.button.title = symbol ? @"" : icon[@"icon"]; cell.button.font = symbol ? [NSFont systemFontOfSize:24] : bb_font(icon[@"font"],24);
    cell.button.toolTip = icon[@"name"]; cell.button.accessibilityLabel = icon[@"name"];
    cell.button.tag = path.item; cell.button.target = self; cell.button.action = @selector(selectIcon:);
    cell.button.state = [collection.selectionIndexPaths containsObject:path] ? NSControlStateValueOn : NSControlStateValueOff;
    return cell;
}
- (void)selectIcon:(NSButton *)sender {
    sender.state = NSControlStateValueOn;
    NSIndexPath *path = [NSIndexPath indexPathForItem:sender.tag inSection:0];
    self.collection.selectionIndexPaths = [NSSet setWithObject:path];
    [self collectionView:self.collection didSelectItemsAtIndexPaths:self.collection.selectionIndexPaths];
}
- (void)collectionView:(NSCollectionView *)collection didSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)paths {
    NSIndexPath *path = paths.anyObject; if (!path || path.item < 0 || (NSUInteger)path.item >= self.results.count) return;
    self.selection = self.results[path.item]; self.detail.stringValue = self.selection[@"name"];
    self.use.enabled = self.selection[@"font"] || bb_symbol(self.selection[@"name"]) != nil;
}
- (void)cancel:(id)sender { [self.window.sheetParent endSheet:self.window]; [self.window orderOut:nil]; }
- (void)choose:(id)sender { if (!self.selection || !self.use.enabled) return; self.selected(self.selection[@"icon"],self.selection[@"font"]); [self cancel:nil]; }
@end

void bb_icon_picker(NSWindow *parent, NSString *font, void (^selected)(NSString *, NSString *)) {
    if (iconPicker.window.sheetParent) return;
    iconPicker = [BBIconPicker new]; iconPicker.selected = selected;
    if ([font isKindOfClass:NSString.class] && [iconPicker.source itemWithTitle:font]) { [iconPicker.source selectItemWithTitle:font]; [iconPicker sourceChanged:nil]; }
    [parent beginSheet:iconPicker.window completionHandler:nil]; [iconPicker.window makeFirstResponder:iconPicker.search];
}
