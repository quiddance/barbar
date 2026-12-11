#import "settings.h"

static NSPasteboardType const BBWidgetDrag = @"io.barbar.widget-layout";

@interface BBLayoutEditor : NSStackView <NSTableViewDataSource, NSTableViewDelegate, BBSettingsControlGroup>
@property NSMutableDictionary<NSString *, NSMutableArray<NSMutableDictionary *> *> *lanes;
@property NSMutableArray<NSTableView *> *tables;
@property NSArray<NSString *> *positions;
@property NSStackView *notchRow;
@property NSButton *notchToggle;
@property NSButton *collapse;
@property NSMutableArray<NSControl *> *actions;
@property BOOL controlsEnabled;
@property (copy) void (^changed)(NSDictionary *);
@end

@implementation BBLayoutEditor
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return self.lanes[table.identifier].count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSDictionary *item = self.lanes[table.identifier][row];
    NSButton *toggle = [NSButton checkboxWithTitle:@"" target:self action:@selector(toggleWidget:)];
    toggle.identifier = item[@"name"]; toggle.state = [item[@"visible"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    toggle.toolTip = item[@"name"]; toggle.font = [NSFont systemFontOfSize:12];
    toggle.accessibilityLabel = [[@"Show " stringByAppendingString:bb_widget_display_title(item)] stringByAppendingString:[item[@"collapsed"] boolValue] ? @", in overflow" : @""];
    NSTableCellView *cell = [NSTableCellView new];
    NSTextField *name = [NSTextField labelWithString:[bb_widget_display_title(item) stringByAppendingString:[item[@"collapsed"] boolValue] ? @"  · More" : @""]]; name.font = [NSFont systemFontOfSize:12]; name.lineBreakMode = NSLineBreakByTruncatingTail; name.toolTip = item[@"name"];
    toggle.translatesAutoresizingMaskIntoConstraints = NO; name.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:toggle]; [cell addSubview:name]; cell.textField = name;
    [NSLayoutConstraint activateConstraints:@[[toggle.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4], [toggle.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor], [toggle.widthAnchor constraintEqualToConstant:18], [name.leadingAnchor constraintEqualToAnchor:toggle.trailingAnchor constant:5], [name.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4], [name.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]]];
    return cell;
}
- (NSMutableDictionary *)widget:(NSString *)name lane:(NSString **)position index:(NSInteger *)index {
    for (NSString *lane in self.positions) for (NSUInteger row=0; row<self.lanes[lane].count; row++) {
        NSMutableDictionary *item = self.lanes[lane][row];
        if ([item[@"name"] isEqual:name]) { if (position) *position = lane; if (index) *index = row; return item; }
    }
    return nil;
}
- (void)toggleWidget:(NSButton *)button {
    NSMutableDictionary *item = [self widget:button.identifier lane:nil index:nil];
    item[@"visible"] = button.state == NSControlStateValueOn ? @YES : @NO;
    self.changed(@{@"name":button.identifier,@"drawing":[item[@"visible"] boolValue] ? NSNull.null : @NO});
}
- (void)collapseSelected:(id)sender {
    for (NSTableView *table in self.tables) if (table.selectedRow >= 0) {
        NSMutableDictionary *item = self.lanes[table.identifier][table.selectedRow];
        item[@"collapsed"] = @(![item[@"collapsed"] boolValue]);
        self.changed(@{@"name":item[@"name"],@"collapsed":item[@"collapsed"]});
        [table reloadData]; [self setSettingsEnabled:self.controlsEnabled]; return;
    }
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    NSPasteboardItem *item = [NSPasteboardItem new];
    [item setString:self.lanes[table.identifier][row][@"name"] forType:BBWidgetDrag]; return item;
}
- (NSDragOperation)tableView:(NSTableView *)table validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
    if (![self.tables containsObject:info.draggingSource] || ![self widget:[info.draggingPasteboard stringForType:BBWidgetDrag] lane:nil index:nil]) return NSDragOperationNone;
    [table setDropRow:MAX(0,row) dropOperation:NSTableViewDropAbove]; return NSDragOperationMove;
}
- (void)move:(NSString *)name to:(NSString *)lane row:(NSInteger)row {
    NSString *oldLane; NSInteger oldRow;
    NSMutableDictionary *item = [self widget:name lane:&oldLane index:&oldRow];
    if (!item || !self.lanes[lane]) return;
    [self.lanes[oldLane] removeObjectAtIndex:oldRow];
    if ([oldLane isEqual:lane] && row > oldRow) row--;
    row = MIN(MAX(0,row),(NSInteger)self.lanes[lane].count);
    [self.lanes[lane] insertObject:item atIndex:row];
    if ([lane hasPrefix:@"notch_"]) { self.notchRow.hidden = NO; self.notchToggle.title = @"Hide notch positions"; }
    NSMutableArray *order = [NSMutableArray new];
    for (NSString *position in self.positions) for (NSDictionary *entry in self.lanes[position]) [order addObject:entry[@"name"]];
    for (NSTableView *table in self.tables) { [table reloadData]; [table deselectAll:nil]; if ([table.identifier isEqual:lane]) [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO]; }
    self.changed(@{@"layout":order,@"name":name,@"position":lane});
}
- (BOOL)tableView:(NSTableView *)table acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation {
    [self move:[info.draggingPasteboard stringForType:BBWidgetDrag] to:table.identifier row:row]; return YES;
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    NSTableView *selected = note.object;
    [self setSettingsEnabled:self.controlsEnabled];
    if (selected.selectedRow < 0) return;
    for (NSTableView *table in self.tables) if (table != selected) [table deselectAll:nil];
    self.changed(@{@"selected":self.lanes[selected.identifier][selected.selectedRow][@"name"]});
}
- (void)setSettingsEnabled:(BOOL)enabled {
    self.controlsEnabled = enabled;
    NSTableView *selected;
    for (NSTableView *table in self.tables) if (table.selectedRow >= 0) selected = table;
    self.collapse.state = selected && [self.lanes[selected.identifier][selected.selectedRow][@"collapsed"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSControl *control in self.actions) {
        control.enabled = enabled && selected != nil;
        if (control.tag == -1) control.enabled = control.enabled && selected.selectedRow > 0;
        if (control.tag == 1) control.enabled = control.enabled && selected.selectedRow + 1 < selected.numberOfRows;
    }
}
- (void)editAppearance:(id)sender {
    for (NSTableView *table in self.tables) if (table.selectedRow >= 0) { self.changed(@{@"selected":self.lanes[table.identifier][table.selectedRow][@"name"],@"edit":@YES}); return; }
}
- (void)toggleNotch:(id)sender {
    self.notchRow.hidden = !self.notchRow.hidden;
    self.notchToggle.title = self.notchRow.hidden ? @"Show notch positions" : @"Hide notch positions";
}
- (void)moveSelected:(NSButton *)button {
    for (NSTableView *table in self.tables) if (table.selectedRow >= 0) {
        NSInteger row = table.selectedRow;
        [self move:self.lanes[table.identifier][row][@"name"] to:table.identifier row:row + (button.tag < 0 ? -1 : 2)]; return;
    }
}
- (void)changeLane:(NSPopUpButton *)picker {
    NSString *lane = picker.selectedItem.representedObject;
    for (NSTableView *table in self.tables) if (table.selectedRow >= 0 && lane) {
        NSString *name = self.lanes[table.identifier][table.selectedRow][@"name"];
        [self move:name to:lane row:self.lanes[lane].count]; break;
    }
    [picker selectItemAtIndex:0];
}
@end

NSView *bb_layout_settings_view(NSArray *catalog, NSDictionary *overrides, NSArray *order, NSString *selected, void (^changed)(NSDictionary *)) {
    BBLayoutEditor *editor = [BBLayoutEditor new]; editor.orientation = NSUserInterfaceLayoutOrientationVertical; editor.alignment = NSLayoutAttributeLeading; editor.spacing = 12;
    editor.positions = @[@"left",@"center",@"right",@"notch_left",@"notch_right"];
    editor.lanes = [NSMutableDictionary new]; editor.tables = [NSMutableArray new]; editor.changed = changed; editor.actions = [NSMutableArray new]; editor.controlsEnabled = YES;
    for (NSString *position in editor.positions) editor.lanes[position] = [NSMutableArray new];
    NSArray *sorted = [catalog sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSUInteger left = [order indexOfObject:a[@"item"][@"name"]], right = [order indexOfObject:b[@"item"][@"name"]];
        if (left != right) return left < right ? NSOrderedAscending : NSOrderedDescending;
        return [(a[@"order"] ?: @NSIntegerMax) compare:(b[@"order"] ?: @NSIntegerMax)];
    }];
    for (NSDictionary *entry in sorted) {
        NSDictionary *item = entry[@"item"], *override = overrides[item[@"name"]];
        if ([item[@"position"] isEqual:@"popup"] || [item[@"kind"] isEqual:@"bracket"]) continue;
        NSString *position = override[@"position"] ?: item[@"position"];
        if (!editor.lanes[position]) continue;
        [editor.lanes[position] addObject:[@{@"name":item[@"name"],@"display_name":bb_widget_display_title(item),@"collapsed":override[@"collapsed"] ?: item[@"collapsed"] ?: @NO,@"visible":!override[@"drawing"] || [override[@"drawing"] boolValue] ? @YES : @NO} mutableCopy]];
    }
    NSStackView *row = nil;
    NSDictionary *titles = @{@"left":@"Left",@"center":@"Center",@"right":@"Right",@"notch_left":@"Left of notch",@"notch_right":@"Right of notch"};
    for (NSUInteger index=0; index<editor.positions.count; index++) {
        NSString *position = editor.positions[index];

        if (index == 0 || index == 3) {
            if (index == 3) {
                editor.notchToggle = [NSButton buttonWithTitle:@"Show notch positions" target:editor action:@selector(toggleNotch:)];
                editor.notchToggle.bordered = NO; editor.notchToggle.contentTintColor = NSColor.secondaryLabelColor;
                [editor addArrangedSubview:editor.notchToggle];
            }
            row = [NSStackView new]; row.orientation = NSUserInterfaceLayoutOrientationHorizontal; row.distribution = NSStackViewDistributionFillEqually; row.spacing = 10;
            if (index == 3) { editor.notchRow = row; row.hidden = !editor.lanes[@"notch_left"].count && !editor.lanes[@"notch_right"].count; if (!row.hidden) editor.notchToggle.title = @"Hide notch positions"; }
            [editor addArrangedSubview:row]; [row.widthAnchor constraintEqualToAnchor:editor.widthAnchor].active = YES;
        }
        NSStackView *column = [NSStackView new]; column.orientation = NSUserInterfaceLayoutOrientationVertical; column.alignment = NSLayoutAttributeLeading;
        NSTextField *heading = [NSTextField labelWithString:titles[position]]; heading.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]; [column addArrangedSubview:heading];
        NSTableView *table = [NSTableView new]; table.identifier = position; table.headerView = nil; table.rowHeight = 36; table.target=editor; table.doubleAction=@selector(editAppearance:); table.dataSource = editor; table.delegate = editor; table.style = NSTableViewStyleInset; table.accessibilityLabel = [titles[position] stringByAppendingString:@" widgets"];
        NSTableColumn *cell = [[NSTableColumn alloc] initWithIdentifier:@"widget"]; [table addTableColumn:cell]; table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
        [table registerForDraggedTypes:@[BBWidgetDrag]]; [table setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
        NSScrollView *scroll = [NSScrollView new]; scroll.documentView = table; scroll.hasVerticalScroller = YES; scroll.borderType = NSNoBorder; scroll.wantsLayer=YES; scroll.layer.cornerRadius=10; scroll.layer.masksToBounds=YES; scroll.backgroundColor=NSColor.controlBackgroundColor;
        [column addArrangedSubview:scroll]; [scroll.heightAnchor constraintEqualToConstant:index >= 3 ? 120 : 252].active = YES; [scroll.widthAnchor constraintEqualToAnchor:column.widthAnchor].active = YES;
        [editor.tables addObject:table]; [row addArrangedSubview:column];
    }
    NSStackView *actions = [NSStackView new]; actions.orientation = NSUserInterfaceLayoutOrientationHorizontal; actions.spacing = 8;
    for (NSString *title in @[@"Move Up",@"Move Down"]) { NSButton *button = [NSButton buttonWithTitle:title target:editor action:@selector(moveSelected:)]; button.tag = [title isEqual:@"Move Up"] ? -1 : 1; [actions addArrangedSubview:button]; [editor.actions addObject:button]; }
    NSPopUpButton *destination = [NSPopUpButton new]; [destination addItemWithTitle:@"Move to…"];
    for (NSString *lane in editor.positions) { [destination addItemWithTitle:titles[lane]]; destination.lastItem.representedObject = lane; }
    destination.target = editor; destination.action = @selector(changeLane:); [actions addArrangedSubview:destination]; [editor.actions addObject:destination];
    NSButton *edit = [NSButton buttonWithTitle:@"Configure…" target:editor action:@selector(editAppearance:)]; [actions addArrangedSubview:edit]; [editor.actions addObject:edit];
    editor.collapse = [NSButton checkboxWithTitle:@"Keep in overflow" target:editor action:@selector(collapseSelected:)]; [editor.actions addObject:editor.collapse];
    [editor addArrangedSubview:actions];
    [editor addArrangedSubview:editor.collapse];
    for (NSTableView *table in editor.tables) {
        NSUInteger index = [editor.lanes[table.identifier] indexOfObjectPassingTest:^BOOL(NSDictionary *item, NSUInteger i, BOOL *stop) { return [item[@"name"] isEqual:selected]; }];
        if (index != NSNotFound) { [table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO]; [table scrollRowToVisible:index]; }
    }
    [editor setSettingsEnabled:YES];
    return editor;
}
