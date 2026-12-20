#import "ProfileSettingsViewController.h"
#import "AmethystGlassControl.h"
#import "AppSheet.h"
#import "ThemeManager.h"
#import "LauncherPreferences.h"
#import "PLProfiles.h"
#import "MinecraftResourceUtils.h"
#import "SimpleFPEConfig.h"
#import "utils.h"
#import "ErrorPresenter.h"
#import "HapticManager.h"
#import "AmethystBlurView.h"

@interface ProfileSettingsViewController () <UITableViewDelegate, UITableViewDataSource>
@property (nonatomic) UITableView *tableView;
@property (nonatomic) NSArray *sections;

@property (nonatomic) NSString *pendingVersion;

@property (nonatomic) NSArray *rendererKeys;
@property (nonatomic) NSArray *rendererNames;
@property (nonatomic) NSArray *lwjglList;
@property (nonatomic) NSArray *touchControlList;
@property (nonatomic) NSArray *gamepadControlList;
@property (nonatomic) NSArray *javaList;
@end

@implementation ProfileSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    [self loadLists];
    [self buildSections];
    [self setup];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:ThemeDidChangeNotification object:nil];
    [self updateColors];

    self.oldName = self.profile[@"name"];
    if (self.oldName.length == 0) {
        self.profile[@"name"] = @"New Profile";
    }
    self.pendingVersion = self.profile[@"lastVersionId"];
    // Realtime frosted backdrop behind the whole panel
    [AmethystBlurView installInView:self.view];

}

- (void)loadLists {
    _rendererKeys = getRendererKeys(YES);
    _rendererNames = getRendererNames(YES);
    _lwjglList = getLwjglVersions(YES);

    NSString *ctrlPath = amethyst_control_path(nil);
    _touchControlList = [self listFilesAtPath:ctrlPath];

    NSString *gamepadPath = amethyst_control_path(@"gamepads");
    _gamepadControlList = [self listFilesAtPath:gamepadPath];

    NSMutableArray *java = [getPrefObject(@"java.java_homes") allKeys].mutableCopy;
    [java sortUsingSelector:@selector(compare:)];
    java[0] = @"(default)";
    _javaList = java;
}

- (void)buildSections {
    NSString *gameDirPlaceholder = [NSString stringWithFormat:@". -> /Documents/instances/%@", getPrefObject(@"general.game_directory")];

    _sections = @[
        @{@"title": @"General", @"items": @[
            @{@"type": @"text", @"label": localize(@"preference.profile.title.name", nil), @"key": @"name", @"placeholder": @"(Default)"},
            @{@"type": @"version", @"label": localize(@"preference.profile.title.version", nil), @"key": @"lastVersionId"},
            @{@"type": @"text", @"label": localize(@"preference.title.game_directory", nil), @"key": @"gameDir", @"placeholder": gameDirPlaceholder},
        ]},
        @{@"title": @"Video", @"items": @[
            @{@"type": @"picker", @"label": localize(@"preference.title.renderer", nil), @"key": @"renderer", @"options": [self buildRendererOptions]},
            @{@"type": @"switch", @"label": @"SimpleFPEWrapper", @"key": @"simplefpe", @"globalKey": @"simplefpe.enabled", @"detail": @"Fixed-function GL over EGL (iOS 16.3+)"},
            @{@"type": @"picker", @"label": localize(@"preference.title.lwjgl_version", nil), @"key": @"lwjglVersion", @"options": _lwjglList},
        ]},
        @{@"title": @"Controls", @"items": @[
            @{@"type": @"picker", @"label": localize(@"preference.profile.title.default_touch_control", nil), @"key": @"defaultTouchCtrl", @"options": _touchControlList},
            @{@"type": @"picker", @"label": localize(@"preference.profile.title.default_gamepad_control", nil), @"key": @"defaultGamepadCtrl", @"options": _gamepadControlList},
        ]},
        @{@"title": @"Java", @"items": @[
            @{@"type": @"picker", @"label": localize(@"preference.manage_runtime.header.default", nil), @"key": @"javaVersion", @"options": _javaList},
            @{@"type": @"text", @"label": localize(@"preference.title.java_args", nil), @"key": @"javaArgs", @"placeholder": @"(default)"},
        ]},
    ];
}

- (NSArray *)buildRendererOptions {
    NSMutableArray *opts = [NSMutableArray array];
    for (NSUInteger i = 0; i < _rendererKeys.count && i < _rendererNames.count; i++) {
        [opts addObject:@{
            @"key": _rendererKeys[i],
            @"name": _rendererNames[i]
        }];
    }
    return opts;
}

- (NSArray *)listFilesAtPath:(NSString *)path {
    NSArray *dirContents = [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil];
    NSMutableArray *files = dirContents ? [dirContents mutableCopy] : [NSMutableArray array];
    for (int i = 0; i < files.count;) {
        if ([files[i] hasSuffix:@".json"]) {
            i++;
        } else {
            [files removeObjectAtIndex:i];
        }
    }
    [files insertObject:@"(default)" atIndex:0];
    return files;
}

#pragma mark - Value helpers

- (NSString *)profileValueForKey:(NSString *)key {
    NSString *value = _profile[key];
    if (value.length > 0) return value;
    return @"(default)";
}

- (void)setProfileValue:(NSString *)value forKey:(NSString *)key {
    if ([value isEqualToString:@"(default)"]) {
        [_profile removeObjectForKey:key];
    } else if (value) {
        _profile[key] = value;
    }
}

- (NSString *)effectiveRenderer {
    NSString *renderer = _profile[@"renderer"];
    if (![renderer isKindOfClass:[NSString class]] || renderer.length == 0) {
        renderer = getPrefObject(@"renderer");
    }
    return renderer.length > 0 ? renderer : @"auto";
}

- (NSString *)rendererDisplayForKey:(NSString *)key {
    for (NSDictionary *opt in [self buildRendererOptions]) {
        if ([opt[@"key"] isEqualToString:key]) return opt[@"name"];
    }
    return key;
}

#pragma mark - Setup UI

- (void)setup {
    self.view.clipsToBounds = YES;
    self.navigationItem.title = @"Profile Settings";
    if (self.navigationController) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(saveProfile)];
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    }

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.delegate = self;
    _tableView.dataSource = self;
    _tableView.backgroundColor = [UIColor clearColor];
    _tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:_tableView];

    [NSLayoutConstraint activateConstraints:@[
        [_tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)saveProfile {
    if ([_profile[@"name"] length] == 0 && self.oldName.length > 0) {
        _profile[@"name"] = self.oldName;
    }

    NSString *newName = _profile[@"name"];
    if ([self.oldName isEqualToString:newName]) {
        PLProfiles.current.profiles[self.oldName] = _profile;
    } else if (!PLProfiles.current.profiles[newName]) {
        if (self.oldName.length > 0) {
            [PLProfiles.current.profiles removeObjectForKey:self.oldName];
        }
        PLProfiles.current.profiles[newName] = _profile;
        if ([PLProfiles.current.selectedProfileName isEqualToString:self.oldName]) {
            PLProfiles.current.selectedProfileName = newName;
        }
    } else {
        [ErrorPresenter showError:localize(@"Error", nil) message:localize(@"profile.error.name_exists", nil)];
        return;
    }

    [PLProfiles.current save];
    [self dismissSelf];
}

- (void)cancel {
    if ([self.oldName length] > 0 && _profile[@"name"] != self.oldName) {
        _profile[@"name"] = self.oldName;
    }
    [self dismissSelf];
}

- (void)dismissSelf {
    if (self.navigationController && self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    } else if (self.presentingViewController) {
        [self dismissViewControllerAnimated:YES completion:nil];
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)updateColors {
    ThemeManager *theme = ThemeManager.shared;
    self.view.backgroundColor = theme.contentBackgroundColor;
    _tableView.backgroundColor = theme.contentBackgroundColor;
}

#pragma mark - TableView

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [_sections[section][@"items"] count];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _sections[section][@"title"];
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    NSString *title = _sections[section][@"title"];
    if (!title) return nil;

    UIView *header = [[UIView alloc] init];
    header.backgroundColor = [UIColor clearColor];

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    btn.contentEdgeInsets = UIEdgeInsetsMake(0, 16, 0, 0);
    [btn setTitleColor:ThemeManager.shared.secondaryTextColor forState:UIControlStateNormal];
    [btn addTarget:self action:@selector(scrollToSection:) forControlEvents:UIControlEventTouchUpInside];
    btn.tag = section;
    [header addSubview:btn];

    [NSLayoutConstraint activateConstraints:@[
        [btn.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [btn.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [btn.topAnchor constraintEqualToAnchor:header.topAnchor],
        [btn.bottomAnchor constraintEqualToAnchor:header.bottomAnchor],
    ]];

    return header;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 36;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = _sections[indexPath.section][@"items"][indexPath.row];
    if ([item[@"type"] isEqualToString:@"switch"]) return 64;
    return 48;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = _sections[indexPath.section][@"items"][indexPath.row];
    NSString *type = item[@"type"];
    NSString *cellId = type;

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        if ([type isEqualToString:@"text"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellId];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;

            UILabel *label = [[UILabel alloc] init];
            label.translatesAutoresizingMaskIntoConstraints = NO;
            label.font = [UIFont systemFontOfSize:15];
            label.textColor = ThemeManager.shared.primaryTextColor;
            label.tag = 101;
            [cell.contentView addSubview:label];

            UITextField *tf = [[UITextField alloc] init];
            tf.translatesAutoresizingMaskIntoConstraints = NO;
            tf.font = [UIFont systemFontOfSize:14];
            tf.textColor = ThemeManager.shared.secondaryTextColor;
            tf.textAlignment = NSTextAlignmentRight;
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
            tf.tag = 100;
            [tf addTarget:self action:@selector(textFieldChanged:) forControlEvents:UIControlEventEditingChanged];
            [cell.contentView addSubview:tf];

            [NSLayoutConstraint activateConstraints:@[
                [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [label.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
                [label.trailingAnchor constraintLessThanOrEqualToAnchor:tf.leadingAnchor constant:-8],

                [tf.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [tf.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
                [tf.widthAnchor constraintEqualToConstant:200],
            ]];
        } else if ([type isEqualToString:@"picker"] || [type isEqualToString:@"version"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:14];
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.accentColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if ([type isEqualToString:@"switch"]) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellId];
            cell.textLabel.font = [UIFont systemFontOfSize:15];
            cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
            cell.detailTextLabel.numberOfLines = 2;
            cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
            cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
            cell.detailTextLabel.textColor = ThemeManager.shared.secondaryTextColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *sw = [[AmethystSwitch alloc] init];
            [sw addTarget:self action:@selector(simpleFPEToggled:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
    }

    if ([type isEqualToString:@"text"]) {
        UILabel *label = (UILabel *)[cell.contentView viewWithTag:101];
        label.text = item[@"label"];
        UITextField *tf = (UITextField *)[cell.contentView viewWithTag:100];
        tf.placeholder = item[@"placeholder"] ?: @"";
        NSString *val = [self profileValueForKey:item[@"key"]];
        tf.text = [val isEqualToString:@"(default)"] ? nil : val;
    } else if ([type isEqualToString:@"picker"] || [type isEqualToString:@"version"]) {
        cell.textLabel.text = item[@"label"];
    }

    if ([type isEqualToString:@"picker"]) {
        NSString *value = [self profileValueForKey:item[@"key"]];
        if ([item[@"key"] isEqualToString:@"renderer"]) {
            cell.detailTextLabel.text = [self rendererDisplayForKey:value];
        } else {
            cell.detailTextLabel.text = value;
        }
    } else if ([type isEqualToString:@"version"]) {
        NSString *v = self.pendingVersion ?: @"(not set)";
        cell.detailTextLabel.text = v;
    } else if ([type isEqualToString:@"switch"]) {
        cell.textLabel.text = item[@"label"];
        cell.detailTextLabel.text = item[@"detail"];
        UISwitch *sw = (UISwitch *)cell.accessoryView;
        sw.enabled = YES;
        id v = _profile[item[@"key"]];
        BOOL on;
        if ([v isKindOfClass:[NSNumber class]]) {
            on = [v boolValue];
        } else if ([v isKindOfClass:[NSString class]] && [v length] > 0) {
            on = [v boolValue];
        } else {
            NSString *globalKey = item[@"globalKey"];
            on = globalKey ? [getPrefObject(globalKey) boolValue] : NO;
        }
        if ([item[@"key"] isEqualToString:@"simplefpe"]) {
            if (![SimpleFPEConfig isSupportedOnThisDevice]) {
                on = NO;
                sw.enabled = NO;
                cell.detailTextLabel.text = @"Requires iOS 16.3 or newer";
            } else if (![SimpleFPEConfig isRendererSupported:[self effectiveRenderer]]) {
                on = NO;
                cell.detailTextLabel.text = @"Select MobileGL, MobileGlues, ANGLE, LTW, or Mesa EGL";
            }
        }
        sw.on = on;
    }

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = _sections[indexPath.section][@"items"][indexPath.row];
    NSString *type = item[@"type"];

    if ([type isEqualToString:@"picker"]) {
        [self showPickerForItem:item];
    } else if ([type isEqualToString:@"version"]) {
        [self showVersionPicker];
    }
}

- (void)scrollToSection:(UIButton *)sender {
    [HapticManager.shared play:HapticTypeLight];
    NSInteger section = sender.tag;
    NSInteger firstRow = [_tableView numberOfRowsInSection:section];
    if (firstRow > 0) {
        NSIndexPath *ip = [NSIndexPath indexPathForRow:0 inSection:section];
        [_tableView scrollToRowAtIndexPath:ip atScrollPosition:UITableViewScrollPositionTop animated:YES];
    }
}

#pragma mark - Actions

- (void)textFieldChanged:(UITextField *)sender {
    UITableViewCell *cell = (UITableViewCell *)sender.superview.superview;
    NSIndexPath *ip = [_tableView indexPathForCell:cell];
    if (!ip) return;
    NSDictionary *item = _sections[ip.section][@"items"][ip.row];
    [self setProfileValue:sender.text ?: @"" forKey:item[@"key"]];
}

- (void)simpleFPEToggled:(UISwitch *)sender {
    [HapticManager.shared play:HapticTypeLight];
    UIView *v = sender.superview;
    while (v && ![v isKindOfClass:[UITableViewCell class]]) v = v.superview;
    NSIndexPath *ip = [_tableView indexPathForCell:(UITableViewCell *)v];
    if (!ip) return;
    NSDictionary *item = _sections[ip.section][@"items"][ip.row];

    if (sender.on && ![SimpleFPEConfig isSupportedOnThisDevice]) {
        sender.on = NO;
        [ErrorPresenter showInfo:@"SimpleFPEWrapper" message:@"Requires iOS 16.3 or newer."];
        return;
    }
    NSString *renderer = [self effectiveRenderer];
    if (sender.on && ![SimpleFPEConfig isRendererSupported:renderer]) {
        sender.on = NO;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"SimpleFPEWrapper" message:@"SimpleFPEWrapper works with MobileGL, MobileGlues, ANGLE/TinyANGLE, LTW, and Mesa EGL. Switch this profile to MobileGL, or pick another supported renderer in Video settings." preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:@"Switch to MobileGL" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [weakSelf setProfileValue:@ RENDERER_NAME_MOBILEGL forKey:@"renderer"];
            [weakSelf setProfileValue:@"1" forKey:@"simplefpe"];
            [weakSelf.tableView reloadData];
            [HapticManager.shared play:HapticTypeMedium];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self setProfileValue:(sender.on ? @"1" : @"0") forKey:item[@"key"]];
}

- (void)showPickerForItem:(NSDictionary *)item {
    NSArray *options = item[@"options"];
    NSString *currentValue = [self profileValueForKey:item[@"key"]];
    BOOL isRenderer = [item[@"key"] isEqualToString:@"renderer"];

    if (![options isKindOfClass:[NSArray class]] || options.count == 0) {
        [ErrorPresenter showError:@"No Options" message:@"No options available for this setting."];
        return;
    }

    NSMutableArray *opts = [NSMutableArray array];
    NSMutableArray *keys = [NSMutableArray array];
    NSInteger sel = NSNotFound;
    if (isRenderer && [options.firstObject isKindOfClass:[NSDictionary class]]) {
        for (NSDictionary *opt in options) {
            NSString *key = opt[@"key"];
            NSString *name = opt[@"name"];
            if (![key isKindOfClass:[NSString class]]) continue;
            [opts addObject:@{@"title": ([name isKindOfClass:[NSString class]] ? name : key)}];
            [keys addObject:key];
            if ([currentValue isEqualToString:key]) sel = keys.count - 1;
        }
    } else {
        for (NSString *opt in options) {
            if (![opt isKindOfClass:[NSString class]]) continue;
            NSString *display = opt;
            if (![opt isEqualToString:@"(default)"]) display = [opt stringByReplacingCharactersInRange:NSMakeRange(0,1) withString:[[opt substringToIndex:1] capitalizedString]];
            [opts addObject:@{@"title": display}];
            [keys addObject:opt];
            if ([currentValue isEqualToString:opt]) sel = keys.count - 1;
        }
    }
    [AppSheet showOptionsWithTitle:item[@"label"] message:nil options:opts selectedIndex:sel selection:^(NSInteger idx) {
        [self setProfileValue:keys[idx] forKey:item[@"key"]];
        [self.tableView reloadData];
    }];

}

- (void)showVersionPicker {
    NSArray *types = @[@"installed", @"release", @"snapshot", @"old_beta", @"old_alpha"];
    NSArray *typeNames = @[
        localize(@"Installed", nil),
        localize(@"Releases", nil),
        localize(@"Snapshot", nil),
        localize(@"Old-beta", nil),
        localize(@"Old-alpha", nil)
    ];

    NSMutableArray *opts = [NSMutableArray array];
    for (NSUInteger ti = 0; ti < types.count; ti++) {
        [opts addObject:@{@"title": typeNames[ti]}];
    }
    [AppSheet showOptionsWithTitle:localize(@"Select Version", nil) message:nil options:opts selectedIndex:NSNotFound selection:^(NSInteger idx) {
        [self showVersionSubPickerForType:types[idx] typeName:typeNames[idx]];
    }];
}

- (void)showVersionSubPickerForType:(NSString *)type typeName:(NSString *)typeName {
    NSArray *list;
    if ([type isEqualToString:@"installed"]) {
        list = localVersionList;
    } else {
        list = remoteVersionList ? [remoteVersionList filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"(type == %@)", type]] : nil;
    }

    if (list == nil || list.count == 0) {
        [ErrorPresenter showError:@"No Versions" message:[NSString stringWithFormat:@"No %@ versions found.", typeName]];
        return;
    }

    NSMutableArray *opts = [NSMutableArray array];
    NSMutableArray *ids = [NSMutableArray array];
    NSInteger maxItems = MIN(list.count, 60);
    for (NSInteger i = 0; i < maxItems; i++) {
        NSObject *obj = list[i];
        NSString *verId;
        if ([obj isKindOfClass:[NSString class]]) {
            verId = (NSString *)obj;
        } else {
            verId = [obj valueForKey:@"id"];
        }
        if (verId.length == 0) continue;
        [opts addObject:@{@"title": verId}];
        [ids addObject:verId];
    }
    NSInteger sel = [ids indexOfObject:self.pendingVersion];
    [AppSheet showOptionsWithTitle:typeName message:nil options:opts selectedIndex:(sel == NSNotFound ? NSNotFound : (NSInteger)sel) selection:^(NSInteger idx) {
        self.pendingVersion = ids[idx];
        [self setProfileValue:ids[idx] forKey:@"lastVersionId"];
        [self.tableView reloadData];
    }];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end
