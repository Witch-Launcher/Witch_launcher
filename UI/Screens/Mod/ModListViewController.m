#import "ModListViewController.h"
#import "ModDetailViewController.h"
#import "ThemeManager.h"
#import "MainCoordinator.h"
#import "ModrinthService.h"
#import "AmethystProjectCell.h"
#import "HapticManager.h"
#import "DownloadProgressOverlay.h"
#import "DownloadManager.h"
#import "InstalledModsManager.h"
#import "VersionDirectoryManager.h"
#import "LauncherPreferences.h"
#import "ios_uikit_bridge.h"
#import "UIImageView+AFNetworking.h"
#import "CurseForgeService.h"
#import "ModSourceService.h"
#import "AFImageDownloader.h"
#import "AmethystBlurView.h"
#import "UIButton+AmethystGlass.h"
#import "utils.h"
#import "AppSheet.h"
#import "ErrorPresenter.h"

static const CGFloat kModListCellHeight = 90.0;
static const CGFloat kModListIncompatibleCellHeight = 136.0;

static BOOL ModListIsReleaseVersion(NSString *version) {
    if (![version isKindOfClass:[NSString class]] || version.length == 0) return NO;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789."] invertedSet];
    return [version rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

static NSString *ModListMinecraftVersionRange(NSArray *versions) {
    if (![versions isKindOfClass:[NSArray class]] || versions.count == 0) return @"";
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    NSMutableArray<NSString *> *releases = [NSMutableArray array];
    for (id item in versions) {
        if (![item isKindOfClass:[NSString class]] || [(NSString *)item length] == 0) continue;
        [all addObject:item];
        if (ModListIsReleaseVersion(item)) [releases addObject:item];
    }
    NSArray<NSString *> *source = releases.count > 0 ? releases : all;
    if (source.count == 0) return @"";
    NSArray<NSString *> *sorted = [source sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [a compare:b options:NSNumericSearch];
    }];
    if (sorted.count == 1) return sorted.firstObject;
    if ([sorted.firstObject isEqualToString:sorted.lastObject]) return sorted.firstObject;
    return [NSString stringWithFormat:@"%@ – %@", sorted.firstObject, sorted.lastObject];
}

static NSString *ModListLoaderDisplayName(NSString *loader) {
    if (loader.length == 0) return @"";
    if ([loader isEqualToString:@"fabric"]) return @"Fabric";
    if ([loader isEqualToString:@"forge"]) return @"Forge";
    if ([loader isEqualToString:@"neoforge"]) return @"NeoForge";
    if ([loader isEqualToString:@"quilt"]) return @"Quilt";
    if ([loader isEqualToString:@"iris"]) return @"Iris";
    if ([loader isEqualToString:@"vanilla"]) return @"Vanilla";
    return [loader capitalizedString];
}

static NSString *ModListLoadersText(NSArray *loaders) {
    if (![loaders isKindOfClass:[NSArray class]] || loaders.count == 0) return @"";
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in loaders) {
        if (![item isKindOfClass:[NSString class]] || [(NSString *)item length] == 0) continue;
        NSString *lower = [(NSString *)item lowercaseString];
        if ([seen containsObject:lower]) continue;
        [seen addObject:lower];
        [names addObject:ModListLoaderDisplayName(lower)];
    }
    return [names componentsJoinedByString:@", "];
}

static NSString *ModListProfileDescription(NSString *version, NSString *loader) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (version.length > 0) [parts addObject:version];
    if (loader.length > 0) [parts addObject:ModListLoaderDisplayName(loader.lowercaseString)];
    if (parts.count == 0) return localize(@"Unknown", nil);
    return [parts componentsJoinedByString:@" · "];
}

static NSString *ModListCompatibilityWarning(NSDictionary *mod) {
    NSString *targetVersion = [mod[@"_profileTargetVersion"] isKindOfClass:[NSString class]] ? mod[@"_profileTargetVersion"] : @"";
    NSString *targetLoader = [mod[@"_profileTargetLoader"] isKindOfClass:[NSString class]] ? mod[@"_profileTargetLoader"] : @"";
    NSString *line1 = [NSString stringWithFormat:localize(@"mod.no_compatible_with_profile", nil),
                       ModListProfileDescription(targetVersion, targetLoader.lowercaseString)];

    NSMutableArray<NSString *> *supportParts = [NSMutableArray array];
    NSString *range = ModListMinecraftVersionRange(mod[@"game_versions"]);
    if (range.length > 0) {
        [supportParts addObject:[NSString stringWithFormat:localize(@"mod.supports_mc_versions", nil), range]];
    }
    NSString *loaders = ModListLoadersText(mod[@"loaders"]);
    if (loaders.length > 0) {
        [supportParts addObject:[NSString stringWithFormat:localize(@"mod.supports_loaders", nil), loaders]];
    }
    if (supportParts.count == 0) return line1;
    return [NSString stringWithFormat:@"%@\n%@", line1, [supportParts componentsJoinedByString:@" · "]];
}

@interface ModTagView : UIView
@property (nonatomic) UILabel *label;
@end

@implementation ModTagView
- (instancetype)initWithText:(NSString *)text color:(UIColor *)color {
    self = [super init];
    if (self) {
        _label = [[UILabel alloc] init];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        _label.text = text;
        _label.font = [UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
        _label.textColor = UIColor.whiteColor;
        _label.textAlignment = NSTextAlignmentCenter;
        [self addSubview:_label];
        self.backgroundColor = color;
        self.layer.cornerRadius = 3;
        self.clipsToBounds = YES;
        [NSLayoutConstraint activateConstraints:@[
            [_label.topAnchor constraintEqualToAnchor:self.topAnchor constant:2],
            [_label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-2],
            [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:5],
            [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-5],
        ]];
    }
    return self;
}

- (CGSize)intrinsicContentSize {
    CGSize labelSize = [_label intrinsicContentSize];
    return CGSizeMake(ceil(labelSize.width) + 10.0, ceil(labelSize.height) + 4.0);
}
@end

@interface ModCell : UITableViewCell
@property (nonatomic) UIImageView *projectIcon;
@property (nonatomic) UILabel *titleLabel;
@property (nonatomic) UILabel *downloadsLabel;
@property (nonatomic) UILabel *descLabel;
@property (nonatomic) UILabel *compatLabel;
@property (nonatomic) UIStackView *tagsStack;
@property (nonatomic) UIButton *versionBtn;
@property (nonatomic) UIButton *downloadBtn;
@property (nonatomic) NSDictionary *modData;
@property (nonatomic, copy) NSString *installState; // none|installed|update
@property (nonatomic, copy) void(^onVersionTap)(NSDictionary *mod, UIButton *sender);
@property (nonatomic, copy) void(^onDownloadTap)(NSDictionary *mod, UIButton *sender);
- (void)configureWithDict:(NSDictionary *)mod;
@end

@implementation ModCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = ThemeManager.shared.cardBackgroundColor;
        self.layer.cornerRadius = 8;
        self.layer.borderWidth = 1;
        self.layer.borderColor = [ThemeManager.shared.accentColor colorWithAlphaComponent:0.45].CGColor;
        self.clipsToBounds = YES;

        _projectIcon = [[UIImageView alloc] init];
        _projectIcon.translatesAutoresizingMaskIntoConstraints = NO;
        _projectIcon.contentMode = UIViewContentModeScaleAspectFill;
        _projectIcon.clipsToBounds = YES;
        _projectIcon.layer.cornerRadius = 8;
        _projectIcon.tintColor = ThemeManager.shared.secondaryTextColor;
        [self.contentView addSubview:_projectIcon];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        _titleLabel.textColor = ThemeManager.shared.primaryTextColor;
        _titleLabel.numberOfLines = 1;
        [self.contentView addSubview:_titleLabel];

        _downloadsLabel = [[UILabel alloc] init];
        _downloadsLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _downloadsLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightRegular];
        _downloadsLabel.textColor = ThemeManager.shared.accentColor;
        _downloadsLabel.numberOfLines = 1;
        [self.contentView addSubview:_downloadsLabel];

        _descLabel = [[UILabel alloc] init];
        _descLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _descLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        _descLabel.textColor = ThemeManager.shared.secondaryTextColor;
        _descLabel.numberOfLines = 1;
        [self.contentView addSubview:_descLabel];

        _compatLabel = [[UILabel alloc] init];
        _compatLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _compatLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
        _compatLabel.textColor = ThemeManager.shared.warningColor;
        _compatLabel.numberOfLines = 2;
        _compatLabel.hidden = YES;
        [self.contentView addSubview:_compatLabel];

        _tagsStack = [[UIStackView alloc] init];
        _tagsStack.translatesAutoresizingMaskIntoConstraints = NO;
        _tagsStack.axis = UILayoutConstraintAxisHorizontal;
        _tagsStack.spacing = 4;
        _tagsStack.alignment = UIStackViewAlignmentLeading;
        _tagsStack.distribution = UIStackViewDistributionEqualSpacing;
        [self.contentView addSubview:_tagsStack];

        _versionBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _versionBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [_versionBtn setTitle:localize(@"Select Version", nil) forState:UIControlStateNormal];
        [_versionBtn setTitleColor:ThemeManager.shared.primaryTextColor forState:UIControlStateNormal];
        _versionBtn.backgroundColor = ThemeManager.shared.cardBackgroundColor;
        _versionBtn.layer.cornerRadius = 6;
        _versionBtn.layer.borderWidth = 1;
        _versionBtn.layer.borderColor = ThemeManager.shared.separatorColor.CGColor;
        _versionBtn.titleLabel.font = [UIFont systemFontOfSize:9 weight:UIFontWeightMedium];
        _versionBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _versionBtn.titleLabel.minimumScaleFactor = 0.7;
        _versionBtn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _versionBtn.contentEdgeInsets = UIEdgeInsetsMake(2, 4, 2, 4);
        [_versionBtn addTarget:self action:@selector(versionBtnTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_versionBtn];

        _downloadBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _downloadBtn.translatesAutoresizingMaskIntoConstraints = NO;
        [_downloadBtn setTitle:localize(@"Download", nil) forState:UIControlStateNormal];
        [_downloadBtn setTitleColor:ThemeManager.shared.buttonTextColor forState:UIControlStateNormal];
        _downloadBtn.backgroundColor = ThemeManager.shared.accentColor;
        _downloadBtn.layer.cornerRadius = 6;
        _downloadBtn.titleLabel.font = [UIFont systemFontOfSize:9 weight:UIFontWeightSemibold];
        _downloadBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _downloadBtn.titleLabel.minimumScaleFactor = 0.7;
        _downloadBtn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _downloadBtn.contentEdgeInsets = UIEdgeInsetsMake(2, 4, 2, 4);
        [_downloadBtn addTarget:self action:@selector(downloadBtnTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_downloadBtn];

        CGFloat actionBtnWidth = 96;
        CGFloat actionBtnHeight = 24;

        [NSLayoutConstraint activateConstraints:@[
            [_projectIcon.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:10],
            [_projectIcon.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [_projectIcon.widthAnchor constraintEqualToConstant:48],
            [_projectIcon.heightAnchor constraintEqualToConstant:48],

            [_versionBtn.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-10],
            [_versionBtn.widthAnchor constraintEqualToConstant:actionBtnWidth],
            [_versionBtn.heightAnchor constraintEqualToConstant:actionBtnHeight],
            [_versionBtn.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor constant:-(actionBtnHeight / 2.0 + 2)],

            [_downloadBtn.trailingAnchor constraintEqualToAnchor:_versionBtn.trailingAnchor],
            [_downloadBtn.leadingAnchor constraintEqualToAnchor:_versionBtn.leadingAnchor],
            [_downloadBtn.widthAnchor constraintEqualToConstant:actionBtnWidth],
            [_downloadBtn.heightAnchor constraintEqualToConstant:actionBtnHeight],
            [_downloadBtn.topAnchor constraintEqualToAnchor:_versionBtn.bottomAnchor constant:4],

            [_titleLabel.leadingAnchor constraintEqualToAnchor:_projectIcon.trailingAnchor constant:10],
            [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_versionBtn.leadingAnchor constant:-8],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],

            [_downloadsLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_downloadsLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_versionBtn.leadingAnchor constant:-8],
            [_downloadsLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],

            [_descLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_descLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_versionBtn.leadingAnchor constant:-8],
            [_descLabel.topAnchor constraintEqualToAnchor:_downloadsLabel.bottomAnchor constant:1],

            [_tagsStack.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_tagsStack.trailingAnchor constraintLessThanOrEqualToAnchor:_versionBtn.leadingAnchor constant:-8],
            [_tagsStack.topAnchor constraintEqualToAnchor:_descLabel.bottomAnchor constant:4],
            [_tagsStack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-8],

            [_compatLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_compatLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_versionBtn.leadingAnchor constant:-8],
            [_compatLabel.topAnchor constraintEqualToAnchor:_tagsStack.bottomAnchor constant:4],
        ]];

        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateTheme) name:ThemeDidChangeNotification object:nil];
    }
    return self;
}

- (void)updateTheme {
    self.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    self.layer.borderColor = [ThemeManager.shared.accentColor colorWithAlphaComponent:0.45].CGColor;
    _titleLabel.textColor = ThemeManager.shared.primaryTextColor;
    _downloadsLabel.textColor = ThemeManager.shared.accentColor;
    _descLabel.textColor = ThemeManager.shared.secondaryTextColor;
    _compatLabel.textColor = ThemeManager.shared.warningColor;
    _projectIcon.tintColor = ThemeManager.shared.secondaryTextColor;
    _versionBtn.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    _versionBtn.layer.borderColor = ThemeManager.shared.separatorColor.CGColor;
    [_versionBtn setTitleColor:ThemeManager.shared.primaryTextColor forState:UIControlStateNormal];
    [self applyInstallState];
}

- (void)versionBtnTapped {
    if (_onVersionTap && _modData) {
        _onVersionTap(_modData, _versionBtn);
    }
}

- (void)downloadBtnTapped {
    if (_onDownloadTap && _modData) {
        _onDownloadTap(_modData, _downloadBtn);
    }
}

- (void)configureWithDict:(NSDictionary *)mod {
    _modData = mod;
    _titleLabel.text = mod[@"title"];

    NSNumber *downloads = mod[@"downloads"];
    NSString *dlStr = downloads ? [self formatNumber:downloads] : @"0";
    _downloadsLabel.text = [NSString stringWithFormat:@"\u2191 %@ downloads", dlStr];

    _descLabel.text = mod[@"description"];

    NSNumber *profileCompatible = [mod[@"_profileCompatible"] isKindOfClass:[NSNumber class]]
        ? mod[@"_profileCompatible"] : nil;
    if (profileCompatible && !profileCompatible.boolValue) {
        _compatLabel.text = ModListCompatibilityWarning(mod);
        _compatLabel.hidden = NO;
    } else {
        _compatLabel.text = nil;
        _compatLabel.hidden = YES;
    }

    UIImage *placeholder = [UIImage systemImageNamed:@"wrench.and.screwdriver"];
    _projectIcon.image = placeholder;
    _projectIcon.tintColor = ThemeManager.shared.secondaryTextColor;

    NSString *iconURL = mod[@"icon_url"];
    if ([iconURL isKindOfClass:[NSString class]] && iconURL.length > 0) {
        __weak typeof(self) weakSelf = self;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:iconURL]];
        [request setValue:@"Witch/1.0" forHTTPHeaderField:@"User-Agent"];
        [_projectIcon setImageWithURLRequest:request
                           placeholderImage:placeholder
                                    success:^(NSURLRequest *request, NSHTTPURLResponse *response, UIImage *image) {
                                        weakSelf.projectIcon.image = image;
                                        weakSelf.projectIcon.tintColor = [UIColor clearColor];
                                    } failure:^(NSURLRequest *request, NSHTTPURLResponse *response, NSError *error) {
                                        weakSelf.projectIcon.tintColor = ThemeManager.shared.secondaryTextColor;
                                        NSLog(@"[ModList] Icon load failed: %@, error: %@", iconURL, error);
                                    }];
    }

    for (UIView *v in _tagsStack.arrangedSubviews) {
        [_tagsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    NSArray *loaders = mod[@"loaders"];
    for (NSString *loader in loaders) {
        UIColor *color;
        if ([loader isEqualToString:@"fabric"]) color = [UIColor colorWithRed:0.85 green:0.65 blue:0.13 alpha:1];
        else if ([loader isEqualToString:@"forge"]) color = [UIColor colorWithRed:0.20 green:0.60 blue:0.86 alpha:1];
        else if ([loader isEqualToString:@"neoforge"]) color = [UIColor colorWithRed:0.90 green:0.40 blue:0.20 alpha:1];
        else if ([loader isEqualToString:@"quilt"]) color = [UIColor colorWithRed:0.50 green:0.30 blue:0.80 alpha:1];
        else color = ThemeManager.shared.secondaryTextColor;
        ModTagView *tag = [[ModTagView alloc] initWithText:[loader capitalizedString] color:color];
        [_tagsStack addArrangedSubview:tag];
    }

    [self applyInstallState];
}

- (void)applyInstallState {
    ThemeManager *theme = ThemeManager.shared;
    if ([_installState isEqualToString:@"installed"]) {
        [_downloadBtn setTitle:localize(@"Installed", nil) forState:UIControlStateNormal];
        _downloadBtn.backgroundColor = theme.successColor;
        [_downloadBtn setTitleColor:[theme contrastTextColorForBackground:theme.successColor] forState:UIControlStateNormal];
    } else if ([_installState isEqualToString:@"update"]) {
        [_downloadBtn setTitle:localize(@"Update", nil) forState:UIControlStateNormal];
        _downloadBtn.backgroundColor = theme.warningColor;
        [_downloadBtn setTitleColor:[theme contrastTextColorForBackground:theme.warningColor] forState:UIControlStateNormal];
    } else {
        [_downloadBtn setTitle:localize(@"Download", nil) forState:UIControlStateNormal];
        _downloadBtn.backgroundColor = theme.accentColor;
        [_downloadBtn setTitleColor:theme.buttonTextColor forState:UIControlStateNormal];
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _projectIcon.image = nil;
    _projectIcon.tintColor = ThemeManager.shared.secondaryTextColor;
    _titleLabel.text = nil;
    _downloadsLabel.text = nil;
    _descLabel.text = nil;
    _compatLabel.text = nil;
    _compatLabel.hidden = YES;
    _modData = nil;
    _onVersionTap = nil;
    _onDownloadTap = nil;
    _installState = nil;
    for (UIView *v in _tagsStack.arrangedSubviews) {
        [_tagsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
}

- (NSString *)formatNumber:(NSNumber *)num {
    long long n = num.longLongValue;
    if (n >= 1000000) return [NSString stringWithFormat:@"%.1fM", n / 1000000.0];
    if (n >= 1000) return [NSString stringWithFormat:@"%.1fK", n / 1000.0];
    return [NSString stringWithFormat:@"%lld", n];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
@end

#pragma mark - Version Picker (scrollable table, avoids UIAlertController lag)

@interface ModVersionPickerViewController : UITableViewController
@property (nonatomic, copy) NSArray<NSDictionary *> *compatibleVersions;
@property (nonatomic, copy) NSArray<NSDictionary *> *otherVersions;
@property (nonatomic, copy) void(^onSelect)(NSDictionary *version);
@end

@implementation ModVersionPickerViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = localize(@"Select Version", nil);
        self.tableView.rowHeight = 52;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [AmethystBlurView installInView:self.view];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancelTapped)];
    self.view.backgroundColor = ThemeManager.shared.contentBackgroundColor;
    // Realtime frosted backdrop, same shared intensity as every other panel.
    // Host in the navigation controller's view so the frost covers the whole
    // sheet (navbar included) and never scrolls away with table content.
    UIView *blurHost = self.navigationController.view ?: self.view;
    [AmethystBlurView installInView:blurHost];
    self.tableView.backgroundColor = AmethystBlurView.blurEnabled ? [UIColor clearColor] : ThemeManager.shared.contentBackgroundColor;
    self.view.backgroundColor = [UIColor clearColor];
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)hasCompatibleSection {
    return _compatibleVersions.count > 0;
}

- (BOOL)hasOtherSection {
    return _otherVersions.count > 0;
}

- (NSArray<NSDictionary *> *)versionsInSection:(NSInteger)section {
    if ([self hasCompatibleSection] && [self hasOtherSection]) {
        return section == 0 ? _compatibleVersions : _otherVersions;
    }
    if ([self hasCompatibleSection]) return _compatibleVersions;
    return _otherVersions;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    NSInteger count = 0;
    if ([self hasCompatibleSection]) count++;
    if ([self hasOtherSection]) count++;
    return MAX(count, 1);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (![self hasCompatibleSection] && ![self hasOtherSection]) return nil;
    if ([self hasCompatibleSection] && [self hasOtherSection]) {
        return section == 0 ? localize(@"Compatible with profile", nil) : localize(@"Other versions", nil);
    }
    if ([self hasCompatibleSection]) return localize(@"Compatible with profile", nil);
    return localize(@"Other versions", nil);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [self versionsInSection:section].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *kVerCell = @"ModVerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kVerCell];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:kVerCell];
    }
    NSDictionary *ver = [self versionsInSection:indexPath.section][indexPath.row];
    cell.backgroundColor = ThemeManager.shared.cardBackgroundColor;
    cell.textLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    cell.textLabel.textColor = ThemeManager.shared.primaryTextColor;
    cell.textLabel.text = ver[@"version_number"];

    NSString *loaders = [ver[@"loaders"] componentsJoinedByString:@", "];
    NSString *mc = [ver[@"game_versions"] componentsJoinedByString:@", "];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:11];
    cell.detailTextLabel.textColor = ThemeManager.shared.secondaryTextColor;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", mc, loaders];
    cell.detailTextLabel.numberOfLines = 1;
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [HapticManager.shared play:HapticTypeLight];
    NSDictionary *ver = [self versionsInSection:indexPath.section][indexPath.row];
    void (^callback)(NSDictionary *) = _onSelect;
    [self dismissViewControllerAnimated:YES completion:^{
        if (callback) callback(ver);
    }];
}

@end

@interface ModListViewController () <UITableViewDelegate, UITableViewDataSource, UISearchBarDelegate>
@property (nonatomic) UISearchBar *searchBar;
@property (nonatomic) UITableView *tableView;
@property (nonatomic) NSMutableArray *mods;
@property (nonatomic) UIActivityIndicatorView *spinner;
@property (nonatomic) UILabel *emptyLabel;
@property (nonatomic) UILabel *errorLabel;
@property (nonatomic) NSTimer *timeoutTimer;
@property (nonatomic) NSString *selectedSource;

@property (nonatomic) NSMutableDictionary *pageCache;
@property (nonatomic) NSMutableArray *pageOffsets;
@property (nonatomic) NSInteger currentOffset;
@property (nonatomic) BOOL hasMore;
@property (nonatomic) BOOL isLoadingMore;
@property (nonatomic) BOOL isFallbackSearch;
@property (nonatomic) NSString *currentQuery;

@property (nonatomic) UIButton *downloadBtn;
@property (nonatomic) UIButton *installBtn;
@property (nonatomic) UIButton *allModsBtn;
@property (nonatomic) UISegmentedControl *sourceControl;
@property (nonatomic) NSLayoutConstraint *sourceControlWidthConstraint;
@property (nonatomic) BOOL showAllMods;
@property (nonatomic) NSDictionary *selectedMod;
@property (nonatomic) NSInteger currentRequestId;

@property (nonatomic) NSURLSessionDownloadTask *currentDownloadTask;
@property (nonatomic) NSMutableArray *currentModDownloadTasks;

@property (nonatomic) NSInteger lastContentOffsetY;
@property (nonatomic) NSInteger pageSize;
@property (nonatomic) BOOL isRestoringPage;
@property (nonatomic) BOOL adjustingContentOffset;

@property (nonatomic) NSMutableArray *dependencyInstallTasks;
@property (nonatomic) DownloadProgressOverlay *dependencyOverlay;
- (void)presentDependencyPopupForVersion:(NSDictionary *)version downloadMod:(NSDictionary *)downloadMod requiredDeps:(NSArray *)requiredDeps titles:(NSDictionary *)titles;
@end

@implementation ModListViewController

+ (void)initialize {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        AFImageDownloader *downloader = [AFImageDownloader defaultInstance];
        AFImageResponseSerializer *serializer = (AFImageResponseSerializer *)downloader.sessionManager.responseSerializer;
        if ([serializer isKindOfClass:[AFImageResponseSerializer class]]) {
            NSMutableSet *types = [serializer.acceptableContentTypes mutableCopy];
            [types addObject:@"image/webp"];
            serializer.acceptableContentTypes = types;
        }
    });
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _selectedSource = @"modrinth";
    _currentModDownloadTasks = [NSMutableArray array];
    _pageSize = 50;

    _pageCache = [NSMutableDictionary dictionary];
    _pageOffsets = [NSMutableArray array];
    _currentOffset = 0;
    _hasMore = YES;
    _isLoadingMore = NO;
    _mods = [NSMutableArray array];
    _lastContentOffsetY = 0;

    [self setup];
    // The other tabs frost their backdrop; Mod was missing this layer and
    // rendered a flat dark veil instead.
    [AmethystBlurView installInView:self.view];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:ThemeDidChangeNotification object:nil];
    [self updateColors];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(versionDidChangeExternal) name:@"VersionDidChangeNotification" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(installedModsDidChange) name:InstalledModsDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updateColors) name:AmethystBlurIntensityDidChangeNotification object:nil];
    [self loadModsWithQuery:@"" offset:0];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // The Mod tab's root page has no title and no back button, so the stock
    // nav bar only renders as an empty slab covering the search area. Hide it
    // here; the pushed detail page shows it again for "Quay lại".
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    _selectedMod = nil;
    _downloadBtn.hidden = YES;
    _installBtn.hidden = YES;
}

- (void)setup {
    self.view.clipsToBounds = YES;

    _searchBar = [[UISearchBar alloc] init];
    _searchBar.translatesAutoresizingMaskIntoConstraints = NO;
    _searchBar.delegate = self;
    _searchBar.placeholder = @"Search mods...";
    _searchBar.searchBarStyle = UISearchBarStyleMinimal;
    [ThemeManager.shared styleSearchBar:_searchBar];
    [self.view addSubview:_searchBar];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    _spinner.translatesAutoresizingMaskIntoConstraints = NO;
    _spinner.hidesWhenStopped = YES;
    [self.view addSubview:_spinner];

    _emptyLabel = [[UILabel alloc] init];
    _emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyLabel.text = localize(@"No mods found.\nTry a different search.", nil);
    _emptyLabel.numberOfLines = 0;
    _emptyLabel.textAlignment = NSTextAlignmentCenter;
    _emptyLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    _emptyLabel.hidden = YES;
    [self.view addSubview:_emptyLabel];

    _errorLabel = [[UILabel alloc] init];
    _errorLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _errorLabel.numberOfLines = 0;
    _errorLabel.textAlignment = NSTextAlignmentCenter;
    _errorLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    _errorLabel.hidden = YES;
    [self.view addSubview:_errorLabel];

    _sourceControl = [[UISegmentedControl alloc] initWithItems:@[@"Modrinth", @"CurseForge"]];
    _sourceControl.translatesAutoresizingMaskIntoConstraints = NO;
    _sourceControl.selectedSegmentIndex = 0;
    _sourceControl.selectedSegmentTintColor = ThemeManager.shared.accentColor;
    _sourceControl.accessibilityLabel = @"Mod source: Modrinth or CurseForge";
    _sourceControl.layer.cornerRadius = 8;
    _sourceControl.clipsToBounds = YES;
    [_sourceControl setTitleTextAttributes:@{NSForegroundColorAttributeName: ThemeManager.shared.primaryTextColor, NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [_sourceControl setTitleTextAttributes:@{NSForegroundColorAttributeName: ThemeManager.shared.buttonTextColor, NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    [_sourceControl addTarget:self action:@selector(sourceChanged) forControlEvents:UIControlEventValueChanged];
    [ThemeManager.shared styleSegmentedControl:_sourceControl];
    [self.view addSubview:_sourceControl];

    _allModsBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _allModsBtn.translatesAutoresizingMaskIntoConstraints = NO;
    _allModsBtn.amethystGlassDisabled = YES;
    [_allModsBtn setTitle:localize(@"All Mods", nil) forState:UIControlStateNormal];
    _allModsBtn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    _allModsBtn.layer.cornerRadius = 8;
    _allModsBtn.layer.borderWidth = 1;
    _allModsBtn.clipsToBounds = YES;
    _allModsBtn.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 8);
    _allModsBtn.accessibilityLabel = localize(@"All Mods", nil);
    [_allModsBtn addTarget:self action:@selector(allModsTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_allModsBtn];
    [self updateAllModsButtonStyle];

    _tableView = [[UITableView alloc] init];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.delegate = self;
    _tableView.dataSource = self;
    _tableView.backgroundColor = [UIColor clearColor];
    _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    _tableView.rowHeight = kModListCellHeight;
    UIRefreshControl *refresh = [[UIRefreshControl alloc] init];
    [refresh addTarget:self action:@selector(pullToRefresh) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = refresh;
    [self.view addSubview:_tableView];

    [_tableView registerClass:[ModCell class] forCellReuseIdentifier:@"ModCell"];

    // Luôn hiển thị toggle CurseForge <-> Modrinth (kể cả khi dùng Witch proxy, không cần own key)
    BOOL showToggle = YES;
    _sourceControl.hidden = !showToggle;
    _sourceControlWidthConstraint = [_sourceControl.widthAnchor constraintEqualToConstant:showToggle ? 160 : 0];
    [NSLayoutConstraint activateConstraints:@[
        [_searchBar.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:8],
        [_searchBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_searchBar.trailingAnchor constraintEqualToAnchor:_allModsBtn.leadingAnchor constant:-8],

        [_allModsBtn.centerYAnchor constraintEqualToAnchor:_searchBar.centerYAnchor],
        [_allModsBtn.trailingAnchor constraintEqualToAnchor:_sourceControl.leadingAnchor constant:-8],
        [_allModsBtn.widthAnchor constraintEqualToConstant:88],
        [_allModsBtn.heightAnchor constraintEqualToConstant:32],

        [_spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],

        [_emptyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_emptyLabel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [_emptyLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:40],
        [_emptyLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-40],

        [_errorLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_errorLabel.topAnchor constraintEqualToAnchor:_spinner.bottomAnchor constant:12],
        [_errorLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:40],
        [_errorLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-40],

        [_sourceControl.centerYAnchor constraintEqualToAnchor:_searchBar.centerYAnchor],
        [_sourceControl.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        _sourceControlWidthConstraint,
        [_sourceControl.heightAnchor constraintEqualToConstant:32],

        [_tableView.topAnchor constraintEqualToAnchor:_searchBar.bottomAnchor constant:4],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

}

- (void)updateColors {
    ThemeManager *theme = ThemeManager.shared;
    if ([AmethystBlurView blurEnabled]) {
        // Clear — the realtime frost behind provides the backdrop. A dark
        // translucent fill here would paint a black 25% veil over the content
        // and make the tab interior darker than its surroundings.
        self.view.backgroundColor = [UIColor clearColor];
    } else {
        self.view.backgroundColor = theme.contentBackgroundColor;
    }
    if (@available(iOS 13.0, *)) {
        [theme styleSearchBar:_searchBar];
    }
    _emptyLabel.textColor = theme.secondaryTextColor;
    _errorLabel.textColor = theme.errorColor;
    [theme styleSegmentedControl:_sourceControl];
    [self updateAllModsButtonStyle];
}

- (void)updateAllModsButtonStyle {
    ThemeManager *theme = ThemeManager.shared;
    UIColor *titleColor = _showAllMods ? theme.buttonTextColor : theme.primaryTextColor;
    UIColor *backgroundColor = _showAllMods ? theme.accentColor : theme.cardBackgroundColor;
    UIColor *borderColor = _showAllMods ? theme.accentColor : theme.separatorColor;
    _allModsBtn.backgroundColor = backgroundColor;
    _allModsBtn.layer.borderColor = borderColor.CGColor;
    [_allModsBtn setTitleColor:titleColor forState:UIControlStateNormal];
    [_allModsBtn setTitleColor:titleColor forState:UIControlStateHighlighted];
    [_allModsBtn setTitleColor:titleColor forState:UIControlStateSelected];
    _allModsBtn.selected = _showAllMods;
}

- (NSString *)selectedVersion {
    VersionProfile *profile = VersionDirectoryManager.shared.currentProfile;
    if (profile.mcVersion) return profile.mcVersion;
    NSString *cv = VersionDirectoryManager.shared.currentVersion;
    if (cv.length > 0) return [VersionProfile cleanMinecraftVersion:cv];
    return @"";
}

- (NSString *)selectedModloader {
    VersionProfile *profile = VersionDirectoryManager.shared.currentProfile;
    if (profile.modLoader) return profile.modLoader;
    return getPrefObject(@"internal.mod_loader") ?: @"Vanilla";
}

- (void)performSearchWithQuery:(NSString *)query
                        offset:(NSInteger)offset
                  loaderFilter:(NSString *)loaderFilter
               gameVersionFilter:(NSString *)gameVersionFilter
                      fallback:(BOOL)fallback
                    completion:(void(^)(NSArray<NSDictionary *> *results, NSError *error))completion {
    NSString *effectiveLoader = fallback ? nil : loaderFilter;
    NSString *effectiveVersion = fallback ? nil : gameVersionFilter;
    if ([_selectedSource isEqualToString:@"curseforge"]) {
        [CurseForgeService.shared searchProjectsWithClassId:6 query:query offset:offset limit:50 loaderFilter:effectiveLoader gameVersionFilter:effectiveVersion completion:completion];
    } else {
        [ModrinthService.shared searchProjectsWithType:@"mod" query:query offset:offset limit:50 categoryFilter:nil loaderFilter:effectiveLoader gameVersionFilter:effectiveVersion completion:completion];
    }
}

- (NSArray<NSDictionary *> *)annotateCompatibilityForResults:(NSArray<NSDictionary *> *)results
                                               targetVersion:(NSString *)targetVersion
                                                targetLoader:(NSString *)targetLoader {
    NSString *loader = targetLoader.lowercaseString ?: @"";
    NSMutableArray<NSDictionary *> *annotated = [NSMutableArray arrayWithCapacity:results.count];
    for (NSDictionary *mod in results) {
        if (![mod isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *mutable = [mod mutableCopy];
        NSArray *gameVersions = [mutable[@"game_versions"] isKindOfClass:[NSArray class]] ? mutable[@"game_versions"] : @[];
        NSArray *loaders = [mutable[@"loaders"] isKindOfClass:[NSArray class]] ? mutable[@"loaders"] : @[];
        BOOL versionCompatible = targetVersion.length == 0 || [gameVersions containsObject:targetVersion];
        BOOL loaderCompatible = loader.length == 0 || [loader isEqualToString:@"vanilla"] || [loaders containsObject:loader];
        mutable[@"_profileCompatible"] = @(versionCompatible && loaderCompatible);
        mutable[@"_profileTargetVersion"] = targetVersion ?: @"";
        mutable[@"_profileTargetLoader"] = targetLoader ?: @"";
        [annotated addObject:mutable];
    }
    return annotated;
}

- (void)loadModsWithQuery:(NSString *)query offset:(NSInteger)offset {
    _currentRequestId++;
    NSInteger requestId = _currentRequestId;

    if (offset == 0) {
        _currentOffset = 0;
        _hasMore = YES;
        _isFallbackSearch = NO;
        _currentQuery = query;
        [_pageCache removeAllObjects];
        [_pageOffsets removeAllObjects];
        [_spinner startAnimating];
        _tableView.hidden = YES;
        _emptyLabel.hidden = YES;
        _errorLabel.hidden = YES;
        [_timeoutTimer invalidate];

        __weak typeof(self) weakSelf = self;
        _timeoutTimer = [NSTimer scheduledTimerWithTimeInterval:15 repeats:NO block:^(NSTimer *timer) {
            if (weakSelf.spinner.isAnimating) {
                [weakSelf.spinner stopAnimating];
                weakSelf.errorLabel.text = localize(@"Request timed out.\nCheck your internet connection.", nil);
                [weakSelf.view bringSubviewToFront:weakSelf.errorLabel];
                weakSelf.errorLabel.hidden = NO;
            }
        }];
    } else {
        _isLoadingMore = YES;
    }

    NSString *loaderFilter = nil;
    NSString *selectedLoader = [self selectedModloader];
    if (!_showAllMods && selectedLoader && ![selectedLoader isEqualToString:@"Vanilla"]) {
        loaderFilter = selectedLoader.lowercaseString;
    }
    NSString *gameVersionFilter = nil;
    NSString *selVer = [self selectedVersion];
    if (!_showAllMods && selVer.length > 0) {
        gameVersionFilter = selVer;
    }
    NSString *targetVersion = selVer ?: @"";
    NSString *targetLoader = selectedLoader ?: @"";

    void (^handleResults)(NSArray *, NSError *) = ^(NSArray<NSDictionary *> *results, NSError *error) {
        if (requestId != self.currentRequestId && offset > 0) return;
        if (requestId != self.currentRequestId && offset == 0) {
            [self.timeoutTimer invalidate];
            [self.spinner stopAnimating];
            [self.tableView.refreshControl endRefreshing];
            return;
        }
        [self.timeoutTimer invalidate];
        [self.spinner stopAnimating];
        [self.tableView.refreshControl endRefreshing];
        self.isLoadingMore = NO;

        if (results) {
            self.hasMore = results.count >= 50;
            self.pageCache[@(offset)] = results;
            if (![self.pageOffsets containsObject:@(offset)]) {
                [self.pageOffsets addObject:@(offset)];
                [self.pageOffsets sortUsingSelector:@selector(compare:)];
            }

            if (offset == 0) {
                self.mods = [results mutableCopy];
            } else {
                [self.mods addObjectsFromArray:results];
            }

            self.errorLabel.hidden = YES;
            self.tableView.hidden = NO;
            self.emptyLabel.hidden = self.mods.count > 0;
            [self.tableView reloadData];
            [self trimModsIfNeeded];
        } else if (error && offset == 0) {
            self.errorLabel.text = error.localizedDescription ?: @"Failed to load mods.";
            self.errorLabel.hidden = NO;
            [self.view bringSubviewToFront:self.errorLabel];
        }
    };

    if (offset > 0) {
        [self performSearchWithQuery:query offset:offset loaderFilter:loaderFilter gameVersionFilter:gameVersionFilter fallback:_isFallbackSearch completion:^(NSArray<NSDictionary *> *results, NSError *error) {
            if (_isFallbackSearch && results.count > 0 && requestId == self.currentRequestId) {
                results = [self annotateCompatibilityForResults:results targetVersion:targetVersion targetLoader:targetLoader];
            }
            handleResults(results, error);
        }];
        return;
    }

    [self performSearchWithQuery:query offset:0 loaderFilter:loaderFilter gameVersionFilter:gameVersionFilter fallback:NO completion:^(NSArray<NSDictionary *> *results, NSError *error) {
        if (requestId != self.currentRequestId) return;

        NSString *trimmedQuery = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        BOOL hasFilters = loaderFilter.length > 0 || gameVersionFilter.length > 0;
        BOOL shouldFallback = error == nil && results.count == 0 && trimmedQuery.length > 0 && hasFilters;
        if (shouldFallback) {
            [self performSearchWithQuery:query offset:0 loaderFilter:loaderFilter gameVersionFilter:gameVersionFilter fallback:YES completion:^(NSArray<NSDictionary *> *fallbackResults, NSError *fallbackError) {
                if (requestId != self.currentRequestId) return;
                if (fallbackError == nil && fallbackResults.count > 0) {
                    self.isFallbackSearch = YES;
                    NSArray<NSDictionary *> *annotated = [self annotateCompatibilityForResults:fallbackResults targetVersion:targetVersion targetLoader:targetLoader];
                    handleResults(annotated, nil);
                } else {
                    handleResults(fallbackResults ?: @[], fallbackError);
                }
            }];
            return;
        }

        handleResults(results, error);
    }];
}

- (void)trimModsIfNeeded {
    NSInteger maxVisible = 60;
    if (self.mods.count <= maxVisible) return;

    NSInteger pagesToRemove = (self.mods.count - maxVisible) / self.pageSize;
    if (pagesToRemove <= 0) return;

    NSInteger removeCount = pagesToRemove * self.pageSize;
    NSRange range = NSMakeRange(0, removeCount);
    [self.mods removeObjectsInRange:range];

    CGFloat offsetY = self.tableView.contentOffset.y;
    CGFloat estimatedCellHeight = kModListCellHeight;
    CGFloat adjustedOffset = offsetY - removeCount * estimatedCellHeight;
    if (adjustedOffset < 0) adjustedOffset = 0;

    // Only drop the *offsets* that left the screen; the cached pages are kept
    // so scrolling back up can restore the trimmed rows (restorePreviousPage
    // inserts from this cache).
    NSInteger remainingRemove = removeCount;
    while (self.pageOffsets.count > 0) {
        NSNumber *firstOffset = self.pageOffsets.firstObject;
        NSArray *page = self.pageCache[firstOffset];
        if (!page) {
            [self.pageOffsets removeObjectAtIndex:0];
            continue;
        }
        if (page.count <= remainingRemove) {
            remainingRemove -= page.count;
            [self.pageOffsets removeObjectAtIndex:0];
        } else {
            break;
        }
    }

    // The programmatic offset change below must not re-arm the auto-load /
    // restore triggers in scrollViewDidScroll (otherwise every page load
    // chains into the next one while the user holds the scroll at the end).
    self.adjustingContentOffset = YES;
    self.tableView.contentOffset = CGPointMake(0, adjustedOffset);
    [self.tableView reloadData];
    self.adjustingContentOffset = NO;
}

- (void)loadMoreMods {
    if (_isLoadingMore || !_hasMore) return;
    NSInteger nextOffset = 0;
    if (self.pageOffsets.count > 0) {
        nextOffset = [self.pageOffsets.lastObject integerValue] + 50;
    }
    [self loadModsWithQuery:_currentQuery ?: @"" offset:nextOffset];
}

- (void)restorePreviousPage {
    if (self.pageOffsets.count == 0 || _isRestoringPage) return;
    _isRestoringPage = YES;
    NSNumber *firstOffset = self.pageOffsets.firstObject;
    if ([firstOffset integerValue] <= 0) { _isRestoringPage = NO; return; }
    NSNumber *prevOffset = @([firstOffset integerValue] - 50);
    NSArray *cachedPage = self.pageCache[prevOffset];
    if (!cachedPage) { _isRestoringPage = NO; return; }

    NSIndexSet *indexes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, cachedPage.count)];
    [self.mods insertObjects:cachedPage atIndexes:indexes];
    [self.pageOffsets insertObject:prevOffset atIndex:0];

    CGFloat offsetY = self.tableView.contentOffset.y;
    self.adjustingContentOffset = YES;
    [self.tableView reloadData];
    CGFloat estimatedCellHeight = kModListCellHeight;
    self.tableView.contentOffset = CGPointMake(0, offsetY + cachedPage.count * estimatedCellHeight);
    self.adjustingContentOffset = NO;
    _isRestoringPage = NO;
}

#pragma mark - Scroll (pagination)

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView || _adjustingContentOffset) return;

    CGFloat offsetY = scrollView.contentOffset.y;
    CGFloat contentHeight = scrollView.contentSize.height;
    CGFloat frameHeight = scrollView.frame.size.height;

    // Only auto-load while the user is actually dragging; never while the
    // view is decelerating into a clamped position or right after our own
    // offset adjustments (see adjustingContentOffset).
    if (offsetY > contentHeight - frameHeight - 150 && _hasMore && !_isLoadingMore && _mods.count > 0 && scrollView.isDragging) {
        [self loadMoreMods];
    }

    if (offsetY < 80 && !_isLoadingMore && !_isRestoringPage && _pageOffsets.count > 0 && scrollView.isDragging) {
        NSNumber *firstOffset = _pageOffsets.firstObject;
        if ([firstOffset integerValue] > 0) {
            [self restorePreviousPage];
        }
    }
}

// Load one more page when a flick/drag releases near the bottom, so the
// auto-load works after the finger lifts without chaining while holding.
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (decelerate) return;
    if (scrollView != _tableView || _adjustingContentOffset || _isLoadingMore || !_hasMore) return;
    CGFloat offsetY = scrollView.contentOffset.y;
    CGFloat contentHeight = scrollView.contentSize.height;
    CGFloat frameHeight = scrollView.frame.size.height;
    if (offsetY > contentHeight - frameHeight - 150 && _mods.count > 0) {
        [self loadMoreMods];
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView || _adjustingContentOffset || _isLoadingMore || !_hasMore) return;
    CGFloat offsetY = scrollView.contentOffset.y;
    CGFloat contentHeight = scrollView.contentSize.height;
    CGFloat frameHeight = scrollView.frame.size.height;
    if (offsetY > contentHeight - frameHeight - 150 && _mods.count > 0) {
        [self loadMoreMods];
    }
}

#pragma mark - Search

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    [self loadModsWithQuery:searchBar.text ?: @"" offset:0];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    if (searchText.length == 0) {
        [self loadModsWithQuery:@"" offset:0];
    }
}

- (void)pullToRefresh {
    [self loadModsWithQuery:_searchBar.text ?: @"" offset:0];
}

- (void)sourceChanged {
    _selectedSource = _sourceControl.selectedSegmentIndex == 0 ? @"modrinth" : @"curseforge";
    [self loadModsWithQuery:_searchBar.text ?: @"" offset:0];
}

- (void)allModsTapped {
    [HapticManager.shared play:HapticTypeLight];
    _showAllMods = !_showAllMods;
    [self updateAllModsButtonStyle];
    [self loadModsWithQuery:_searchBar.text ?: @"" offset:0];
}

#pragma mark - TableView (main mod list)

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _mods.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView == _tableView && indexPath.row < (NSInteger)_mods.count) {
        NSDictionary *mod = _mods[indexPath.row];
        NSNumber *profileCompatible = [mod[@"_profileCompatible"] isKindOfClass:[NSNumber class]]
            ? mod[@"_profileCompatible"] : nil;
        if (profileCompatible && !profileCompatible.boolValue) {
            return kModListIncompatibleCellHeight;
        }
    }
    return kModListCellHeight;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ModCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ModCell" forIndexPath:indexPath];
    cell.installState = [self installStateForMod:_mods[indexPath.row]];
    [cell configureWithDict:_mods[indexPath.row]];
    __weak typeof(self) weakSelf = self;
    cell.onVersionTap = ^(NSDictionary *mod, UIButton *sender) {
        [weakSelf showVersionSelectorForMod:mod fromButton:sender];
    };
    cell.onDownloadTap = ^(NSDictionary *mod, UIButton *sender) {
        [weakSelf showDownloadPopupForMod:mod fromButton:sender];
    };
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [HapticManager.shared play:HapticTypeLight];
    ModDetailViewController *detail = [[ModDetailViewController alloc] initWithMod:_mods[indexPath.row]];
    detail.coordinator = self.coordinator;
    [self.navigationController pushViewController:detail animated:YES];
}

#pragma mark - Side panel actions

- (void)downloadCurrentMod {
    if (!_selectedMod) {
        showDialog(@"No Mod Selected", @"Tap a mod in the list first.");
        return;
    }

    DownloadTask *hubTask = [[DownloadManager shared] beginTaskWithName:(_selectedMod[@"title"] ?: @"Mod") type:DownloadTypeMod];
    __weak typeof(self) weakSelf = self;

    [ModSourceService loadVersionsForMod:_selectedMod completion:^(NSArray<NSDictionary *> *versions, NSError *error) {
        if (error || versions.count == 0) {
            [[DownloadManager shared] completeTask:hubTask error:error];
            showDialog(@"Error", error.localizedDescription ?: @"No versions found for this mod.");
            return;
        }

        NSDictionary *best = [weakSelf bestVersionForSelected:versions];
        if (!best) best = versions.firstObject;

        [hubTask setCancelBlock:^{
            [weakSelf.currentDownloadTask cancel];
            weakSelf.currentDownloadTask = nil;
        }];

        weakSelf.currentDownloadTask = [ModSourceService downloadVersion:best ofMod:weakSelf.selectedMod progress:^(float p) {
            [[DownloadManager shared] updateProgress:p forTask:hubTask];
        } completion:^(NSString *path, NSError *dlError) {
            weakSelf.currentDownloadTask = nil;
            [[DownloadManager shared] completeTask:hubTask error:dlError];
            if (!path && !([dlError.domain isEqualToString:NSURLErrorDomain] && dlError.code == NSURLErrorCancelled)) {
                showDialog(@"Download Failed", dlError.localizedDescription ?: @"Unknown error");
            }
        }];
    }];
}

- (void)installCurrentMod {
    if (!_selectedMod) {
        showDialog(@"No Mod Selected", @"Tap a mod in the list first.");
        return;
    }
    if (VersionDirectoryManager.shared.currentVersionIsVanilla) {
        [ErrorPresenter showVanillaModsUnsupported];
        return;
    }

    DownloadTask *hubTask = [[DownloadManager shared] beginTaskWithName:(_selectedMod[@"title"] ?: @"Mod") type:DownloadTypeMod];
    __weak typeof(self) weakSelf = self;

    [ModSourceService loadVersionsForMod:_selectedMod completion:^(NSArray<NSDictionary *> *versions, NSError *error) {
        if (error || versions.count == 0) {
            [[DownloadManager shared] completeTask:hubTask error:error];
            showDialog(@"Error", error.localizedDescription ?: @"No versions found for this mod.");
            return;
        }

        NSDictionary *best = [weakSelf bestVersionForSelected:versions];
        if (!best) best = versions.firstObject;

        NSString *filename = best[@"filename"] ?: @"mod.jar";
        NSString *targetVersion = [[InstalledModsManager shared] versionKeyForCurrentProfile];

        [hubTask setCancelBlock:^{
            [weakSelf.currentDownloadTask cancel];
            weakSelf.currentDownloadTask = nil;
        }];

        weakSelf.currentDownloadTask = [ModSourceService downloadVersion:best ofMod:weakSelf.selectedMod progress:^(float p) {
            [[DownloadManager shared] updateProgress:p forTask:hubTask];
        } completion:^(NSString *path, NSError *dlError) {
            weakSelf.currentDownloadTask = nil;
            [[DownloadManager shared] completeTask:hubTask error:dlError];
            if (!path) {
                if (!([dlError.domain isEqualToString:NSURLErrorDomain] && dlError.code == NSURLErrorCancelled)) {
                    showDialog(@"Download Failed", dlError.localizedDescription ?: @"Unknown error");
                }
                return;
            }
            NSString *modsDir = [VersionDirectoryManager.shared modsPathForVersion:targetVersion];
            NSString *targetPath = [modsDir stringByAppendingPathComponent:filename];
            if (![targetPath hasSuffix:@".jar"]) targetPath = [targetPath stringByAppendingPathExtension:@"jar"];
            [[NSFileManager defaultManager] createDirectoryAtPath:modsDir withIntermediateDirectories:YES attributes:nil error:nil];
            [[NSFileManager defaultManager] removeItemAtPath:targetPath error:nil];
            NSError *moveError = nil;
            [[NSFileManager defaultManager] moveItemAtPath:path toPath:targetPath error:&moveError];
            if (moveError == nil) {
                NSString *selType = [_selectedMod[@"project_type"] isKindOfClass:[NSString class]] ? _selectedMod[@"project_type"] : @"mod";
                NSString *selSource = [ModSourceService isCurseForgeMod:_selectedMod] ? @"curseforge" : @"modrinth";
                NSString *selCat = [[InstalledModsManager shared] categoryForProjectType:selType];
                NSString *selLoader = [VersionDirectoryManager.shared.currentProfile.modLoader lowercaseString] ?: @"";
                NSString *selIcon = [_selectedMod[@"icon_url"] isKindOfClass:[NSString class]] ? _selectedMod[@"icon_url"] : @"";
                [[InstalledModsManager shared] recordProjectId:_selectedMod[@"project_id"]
                                                          title:_selectedMod[@"title"]
                                                 versionNumber:best[@"version_number"]
                                                        filename:targetPath.lastPathComponent
                                                         iconURL:selIcon
                                                          source:selSource
                                                        category:selCat
                                                       mcVersion:targetVersion
                                                          loader:selLoader
                                                     projectType:selType
                                                         profile:nil];
            } else {
                showDialog(@"Install Failed", moveError.localizedDescription ?: @"Unknown error");
            }
        }];
    }];
}

- (NSDictionary *)bestVersionForSelected:(NSArray<NSDictionary *> *)versions {
    NSString *targetVersion = [self selectedVersion];
    NSString *targetLoader = [[self selectedModloader] lowercaseString];
    for (NSDictionary *ver in versions) {
        NSArray *gameVersions = ver[@"game_versions"];
        NSArray *loaders = ver[@"loaders"];
        BOOL versionMatch = [gameVersions containsObject:targetVersion];
        BOOL loaderMatch = [loaders containsObject:targetLoader];
        if (versionMatch && loaderMatch) return ver;
    }
    for (NSDictionary *ver in versions) {
        if ([ver[@"game_versions"] containsObject:targetVersion]) return ver;
    }
    return nil;
}

- (void)versionDidChangeExternal {
    [self loadModsWithQuery:_searchBar.text ?: @"" offset:0];
}

- (void)installedModsDidChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        [_tableView reloadData];
    });
}

- (NSDate *)parseISODate:(NSString *)str {
    if (str.length == 0) return nil;
    static NSISO8601DateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fmt = [[NSISO8601DateFormatter alloc] init]; });
    return [fmt dateFromString:str];
}

// none | installed | update — based on per-profile manifest + release date.
- (NSString *)installStateForMod:(NSDictionary *)mod {
    NSString *pid = mod[@"project_id"];
    if (pid.length == 0) return @"none";
    NSDictionary *info = [[InstalledModsManager shared] infoForProjectId:pid];
    if (!info) return @"none";
    NSString *filename = info[@"filename"];
    if (filename.length == 0) return @"none";
    NSString *path = [[[InstalledModsManager shared] modsDirForCurrentProfile] stringByAppendingPathComponent:filename];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return @"none";

    NSDate *remote = [self parseISODate:mod[@"date_modified"]];
    double installedAt = [info[@"installed_at"] doubleValue];
    if (remote && installedAt < [remote timeIntervalSince1970]) return @"update";
    return @"installed";
}

#pragma mark - Version Selector

static const NSInteger kModActionLoadingTag = 9001;

- (void)setModActionButtonLoading:(UIButton *)button loading:(BOOL)loading {
    if (!button) return;
    button.enabled = !loading;
    UIActivityIndicatorView *spinner = [button viewWithTag:kModActionLoadingTag];
    if (loading) {
        if (!spinner) {
            spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            spinner.tag = kModActionLoadingTag;
            spinner.translatesAutoresizingMaskIntoConstraints = NO;
            spinner.color = [button titleColorForState:UIControlStateNormal] ?: ThemeManager.shared.primaryTextColor;
            [button addSubview:spinner];
            [NSLayoutConstraint activateConstraints:@[
                [spinner.centerXAnchor constraintEqualToAnchor:button.centerXAnchor],
                [spinner.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
            ]];
        }
        button.titleLabel.alpha = 0;
        [spinner startAnimating];
    } else {
        button.titleLabel.alpha = 1;
        [spinner stopAnimating];
        [spinner removeFromSuperview];
    }
}

- (void)splitVersions:(NSArray *)versions
          compatible:(NSMutableArray **)compatibleOut
               other:(NSMutableArray **)otherOut
        targetVersion:(NSString *)targetVersion
         targetLoader:(NSString *)targetLoader {
    NSMutableArray *compatible = [NSMutableArray array];
    NSMutableArray *other = [NSMutableArray array];
    for (NSDictionary *ver in versions) {
        BOOL versionMatch = targetVersion.length == 0 || [ver[@"game_versions"] containsObject:targetVersion];
        BOOL loaderMatch = targetLoader.length == 0 || [targetLoader isEqualToString:@"vanilla"] || [ver[@"loaders"] containsObject:targetLoader];
        if (versionMatch && loaderMatch) {
            [compatible addObject:ver];
        } else {
            [other addObject:ver];
        }
    }
    *compatibleOut = compatible;
    *otherOut = other;
}

- (void)presentVersionPickerWithCompatible:(NSArray *)compatible
                                    other:(NSArray *)other
                               fromButton:(UIButton *)sender
                                    forMod:(NSDictionary *)mod {
    ModVersionPickerViewController *picker = [[ModVersionPickerViewController alloc] init];
    picker.compatibleVersions = compatible;
    picker.otherVersions = other;

    __weak typeof(self) weakSelf = self;
    picker.onSelect = ^(NSDictionary *version) {
        [weakSelf showDownloadPopupForMod:mod withSelectedVersion:version];
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.view.backgroundColor = UIColor.clearColor;
    // Guarantee the slide-up version sheet is frosted (bottom-up panel).
    [AmethystBlurView installInView:nav.view];
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        if (sheet) {
            sheet.detents = @[
                [UISheetPresentationControllerDetent mediumDetent],
                [UISheetPresentationControllerDetent largeDetent],
            ];
            sheet.prefersGrabberVisible = YES;
            sheet.largestUndimmedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
        }
    }

    UIPopoverPresentationController *popover = nav.popoverPresentationController;
    if (popover && sender) {
        popover.sourceView = sender;
        popover.sourceRect = sender.bounds;
    }

    [self presentViewController:nav animated:YES completion:nil];
}

- (void)showVersionSelectorForMod:(NSDictionary *)mod fromButton:(UIButton *)sender {
    [HapticManager.shared play:HapticTypeLight];

    [self setModActionButtonLoading:sender loading:YES];

    NSString *targetVersion = [self selectedVersion];
    NSString *targetLoader = [[self selectedModloader] lowercaseString];
    __weak typeof(self) weakSelf = self;
    __weak UIButton *weakSender = sender;

    [ModSourceService loadVersionsForMod:mod completion:^(NSArray<NSDictionary *> *versions, NSError *error) {
        [weakSelf handleLoadedVersions:versions error:error targetVersion:targetVersion targetLoader:targetLoader sender:weakSender mod:mod];
    }];
}

- (void)handleLoadedVersions:(NSArray<NSDictionary *> *)versions
                       error:(NSError *)error
               targetVersion:(NSString *)targetVersion
                targetLoader:(NSString *)targetLoader
                      sender:(UIButton *)sender
                         mod:(NSDictionary *)mod {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *compatible = nil;
        NSMutableArray *other = nil;
        if (versions.count > 0) {
            [self splitVersions:versions compatible:&compatible other:&other targetVersion:targetVersion targetLoader:targetLoader];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self setModActionButtonLoading:sender loading:NO];

            if (error || versions.count == 0) {
                showDialog(@"Error", @"No versions found for this mod.");
                return;
            }

            [self presentVersionPickerWithCompatible:compatible other:other fromButton:sender forMod:mod];
        });
    });
}

#pragma mark - Download Popup with Dependencies

- (void)showDownloadPopupForMod:(NSDictionary *)mod fromButton:(UIButton *)sender {
    [self showDownloadPopupForMod:mod withSelectedVersion:nil];
}

- (void)showDownloadPopupForMod:(NSDictionary *)mod withSelectedVersion:(NSDictionary *)selectedVersion {
    [HapticManager.shared play:HapticTypeLight];

    if (selectedVersion) {
        [self showDependencyPopupWithVersion:selectedVersion downloadMod:mod];
        return;
    }

    __weak typeof(self) weakSelf = self;
    [ModSourceService loadVersionsForMod:mod completion:^(NSArray<NSDictionary *> *versions, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || versions.count == 0) {
                showDialog(@"Error", error.localizedDescription ?: @"No versions found for this mod.");
                return;
            }

            NSDictionary *versionToUse = [weakSelf bestVersionForSelected:versions];
            if (!versionToUse) versionToUse = versions.firstObject;

            [weakSelf showDependencyPopupWithVersion:versionToUse downloadMod:mod];
        });
    }];
}

- (void)showDependencyPopupWithVersion:(NSDictionary *)version downloadMod:(NSDictionary *)downloadMod {
    __weak typeof(self) weakSelf = self;

    NSArray *deps = version[@"dependencies"] ?: @[];
    NSMutableArray *requiredDeps = [NSMutableArray array];
    for (NSDictionary *dep in deps) {
        if ([dep[@"dependency_type"] isEqualToString:@"required"]) {
            [requiredDeps addObject:dep];
        }
    }

    NSString *source = [ModSourceService isCurseForgeMod:downloadMod] ? @"curseforge" : @"modrinth";
    NSMutableDictionary *titles = [NSMutableDictionary dictionary];
    dispatch_group_t group = dispatch_group_create();
    for (NSDictionary *dep in requiredDeps) {
        NSString *projectId = dep[@"project_id"];
        if (![projectId isKindOfClass:[NSString class]] || projectId.length == 0) continue;
        dispatch_group_enter(group);
        [ModSourceService loadDetailsForProjectId:projectId source:source completion:^(NSDictionary *project, NSError *error) {
            NSString *title = project[@"title"];
            @synchronized(titles) {
                titles[projectId] = [title isKindOfClass:[NSString class]] && title.length > 0 ? title : projectId;
            }
            dispatch_group_leave(group);
        }];
    }

    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        [weakSelf presentDependencyPopupForVersion:version downloadMod:downloadMod requiredDeps:requiredDeps titles:titles];
    });
}

- (void)presentDependencyPopupForVersion:(NSDictionary *)version downloadMod:(NSDictionary *)downloadMod requiredDeps:(NSArray *)requiredDeps titles:(NSDictionary *)titles {
    __weak typeof(self) weakSelf = self;

    NSString *modTitle = downloadMod[@"title"] ?: localize(@"Mod", nil);
    NSString *versionNumber = version[@"version_number"] ?: @"";
    NSString *message = [NSString stringWithFormat:localize(@"mod.install_prompt", nil), modTitle, versionNumber];

    if (requiredDeps.count > 0) {
        message = [message stringByAppendingString:@"\n\n"];
        message = [message stringByAppendingString:[NSString stringWithFormat:localize(@"mod.requires_dependencies", nil), (long)requiredDeps.count]];
        NSString *modsDir = [self dependencyModsDirectory];
        for (NSDictionary *dep in requiredDeps) {
            NSString *projectId = [dep[@"project_id"] isKindOfClass:[NSString class]] ? dep[@"project_id"] : nil;
            NSString *title = projectId.length > 0 ? titles[projectId] : nil;
            if (title.length == 0) title = localize(@"Unknown", nil);
            BOOL installed = [self isDependencyInstalled:projectId inModsDir:modsDir];
            NSString *status = installed ? localize(@"mod.dependency_installed", nil) : localize(@"mod.dependency_missing", nil);
            message = [message stringByAppendingString:@"\n"];
            message = [message stringByAppendingString:[NSString stringWithFormat:localize(@"mod.dependency_row", nil), title, status]];
        }
    }

    // Check if mod is already installed
    BOOL isInstalled = [self isModInstalled:version];
    NSString *installTitle = isInstalled ? localize(@"mod.reinstall", nil) : localize(@"mod.install_to_profile", nil);

    [AppSheet showOptionsWithTitle:modTitle message:message options:@[
        @{@"title": installTitle, @"icon": @"tray.and.arrow.down"},
        @{@"title": localize(@"mod.download_only", nil), @"icon": @"arrow.down.circle"},
    ] selectedIndex:NSNotFound selection:^(NSInteger idx) {
        if (idx == 0) [weakSelf installModWithDependencies:version downloadMod:downloadMod];
        else [weakSelf downloadModOnly:version downloadMod:downloadMod];
    }];
}

- (BOOL)isModInstalled:(NSDictionary *)version {
    NSString *filename = version[@"filename"] ?: @"";
    if (filename.length == 0) return NO;

    NSString *modsDir = [[InstalledModsManager shared] modsDirForCurrentProfile];
    NSString *modPath = [modsDir stringByAppendingPathComponent:filename];
    if (![modPath hasSuffix:@".jar"]) {
        modPath = [modPath stringByAppendingPathExtension:@"jar"];
    }
    
    return [[NSFileManager defaultManager] fileExistsAtPath:modPath];
}

- (NSString *)dependencyModsDirectory {
    return [[InstalledModsManager shared] modsDirForCurrentProfile];
}

- (BOOL)isDependencyInstalled:(NSString *)projectId inModsDir:(NSString *)modsDir {
    if (projectId.length == 0 || modsDir.length == 0) return NO;

    // The tracker is keyed by project id, so renamed jars are still found.
    NSDictionary *info = [[InstalledModsManager shared] infoForProjectId:projectId
                                                               category:InstalledItemCategoryMod];
    NSString *filename = [info[@"filename"] isKindOfClass:[NSString class]] ? info[@"filename"] : nil;
    if (filename.length == 0) return NO;

    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:[modsDir stringByAppendingPathComponent:filename]]) return YES;
    // Disabled mods live in <mods>/off; still installed, just turned off.
    NSString *offPath = [[modsDir stringByAppendingPathComponent:@"off"] stringByAppendingPathComponent:filename];
    return [fm fileExistsAtPath:offPath];
}

- (void)recordDependencyProjectId:(NSString *)projectId
                            title:(NSString *)title
                    versionNumber:(NSString *)versionNumber
                         filename:(NSString *)filename
                          iconURL:(NSString *)iconURL
                           source:(NSString *)source
                        mcVersion:(NSString *)mcVersion
                           loader:(NSString *)loader {
    [[InstalledModsManager shared] recordProjectId:projectId
                                             title:title
                                     versionNumber:versionNumber
                                          filename:filename
                                           iconURL:iconURL
                                            source:source
                                          category:InstalledItemCategoryMod
                                         mcVersion:mcVersion
                                            loader:loader
                                       projectType:@"mod"
                                           profile:nil];
}

- (void)installModWithDependencies:(NSDictionary *)version downloadMod:(NSDictionary *)downloadMod {
    if (VersionDirectoryManager.shared.currentVersionIsVanilla) {
        [ErrorPresenter showVanillaModsUnsupported];
        return;
    }
    _dependencyInstallTasks = [NSMutableArray array];
    
    // First, install dependencies
    NSArray *deps = version[@"dependencies"] ?: @[];
    NSMutableArray *requiredDeps = [NSMutableArray array];
    for (NSDictionary *dep in deps) {
        if ([dep[@"dependency_type"] isEqualToString:@"required"]) {
            [requiredDeps addObject:dep];
        }
    }
    
    if (requiredDeps.count > 0) {
        _dependencyOverlay = [DownloadProgressOverlay showInView:self.view title:localize(@"progress.installing_deps", nil)];
        [_dependencyOverlay updateProgress:0 message:localize(@"progress.msg.loading_deps", nil)];
        
        __weak typeof(self) weakSelf = self;
        [self installDependencies:requiredDeps index:0 version:version downloadMod:downloadMod completion:^(BOOL success) {
            if (success) {
                [weakSelf installMainMod:version downloadMod:downloadMod];
            } else {
                [_dependencyOverlay dismiss];
            }
        }];
    } else {
        [self installMainMod:version downloadMod:downloadMod];
    }
}

- (void)installDependencies:(NSArray *)deps index:(NSInteger)index version:(NSDictionary *)mainVersion downloadMod:(NSDictionary *)downloadMod completion:(void(^)(BOOL))completion {
    if (deps.count == 0) {
        completion(YES);
        return;
    }
    // Parallel fan-out: every required dependency resolves and downloads on
    // its own, reporting into the top-bar hub so the launch button morphs to
    // cancel and the download list shows live progress and speeds.
    dispatch_group_t group = dispatch_group_create();
    for (NSDictionary *dep in deps) {
        if (![dep isKindOfClass:[NSDictionary class]]) continue;
        NSString *depProjectId = dep[@"project_id"];
        if (![depProjectId isKindOfClass:[NSString class]] || depProjectId.length == 0) continue;
        dispatch_group_enter(group);
        [self installSingleDependency:dep downloadMod:downloadMod completion:^{
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        completion(YES);
    });
}

- (void)installSingleDependency:(NSDictionary *)dep downloadMod:(NSDictionary *)downloadMod completion:(void(^)(void))completion {
    NSString *depProjectId = dep[@"project_id"];
    NSString *depSource = [ModSourceService isCurseForgeMod:downloadMod] ? @"curseforge" : @"modrinth";

    // Skip before any network work when the dependency is already present.
    if ([self isDependencyInstalled:depProjectId inModsDir:[self dependencyModsDirectory]]) {
        if (completion) completion();
        return;
    }
    [ModSourceService loadDetailsForProjectId:depProjectId source:depSource completion:^(NSDictionary *project, NSError *error) {
        if (error || !project) {
            if (completion) completion();
            return;
        }

        NSDictionary *depMod = @{@"project_id": depProjectId, @"_source": depSource};
        [ModSourceService loadVersionsForMod:depMod completion:^(NSArray<NSDictionary *> *depVersions, NSError *vError) {
            if (vError || depVersions.count == 0) {
                if (completion) completion();
                return;
            }

            VersionProfile *profile = VersionDirectoryManager.shared.currentProfile;
            NSString *targetVersion = profile.mcVersion ?: VersionDirectoryManager.shared.currentVersion ?: @"";
            NSString *targetLoader = [profile.modLoader lowercaseString] ?: @"";

            NSDictionary *bestVer = nil;
            for (NSDictionary *dv in depVersions) {
                BOOL vm = targetVersion.length == 0 || [dv[@"game_versions"] containsObject:targetVersion];
                BOOL lm = targetLoader.length == 0 || [targetLoader isEqualToString:@"vanilla"] || [dv[@"loaders"] containsObject:targetLoader];
                if (vm && lm) {
                    bestVer = dv;
                    break;
                }
            }
            if (!bestVer) bestVer = depVersions.firstObject;

            dispatch_async(dispatch_get_main_queue(), ^{
                NSString *depTitle = [project[@"title"] isKindOfClass:[NSString class]] ? project[@"title"] : @"Unknown";
                NSString *depIcon = [project[@"icon_url"] isKindOfClass:[NSString class]] ? project[@"icon_url"] : @"";
                NSString *depVersionNumber = [bestVer[@"version_number"] isKindOfClass:[NSString class]] ? bestVer[@"version_number"] : @"";
                if (_dependencyOverlay) {
                    [_dependencyOverlay dismiss];
                    _dependencyOverlay = nil;
                }

                NSString *filename = [bestVer[@"filename"] isKindOfClass:[NSString class]] ? bestVer[@"filename"] : @"mod.jar";
                NSString *versionKey = [[InstalledModsManager shared] versionKeyForCurrentProfile];
                NSString *mcVersion = profile.mcVersion ?: [VersionProfile cleanMinecraftVersion:versionKey];
                NSString *modsDir = [VersionDirectoryManager.shared modsPathForVersion:versionKey];
                NSString *targetPath = [modsDir stringByAppendingPathComponent:filename];
                if (![targetPath hasSuffix:@".jar"]) targetPath = [targetPath stringByAppendingPathExtension:@"jar"];
                // Untracked but already on disk (manual install or old
                // manifest): keep it, but record it so it shows as installed.
                NSString *offPath = [[modsDir stringByAppendingPathComponent:@"off"] stringByAppendingPathComponent:targetPath.lastPathComponent];
                if ([[NSFileManager defaultManager] fileExistsAtPath:targetPath] ||
                    [[NSFileManager defaultManager] fileExistsAtPath:offPath]) {
                    [self recordDependencyProjectId:depProjectId
                                              title:depTitle
                                      versionNumber:depVersionNumber
                                           filename:targetPath.lastPathComponent
                                            iconURL:depIcon
                                             source:depSource
                                          mcVersion:mcVersion
                                             loader:targetLoader];
                    if (completion) completion();
                    return;
                }

                __weak typeof(self) weakSelf = self;
                NSDictionary *depVerMod = @{@"project_id": depProjectId, @"_source": depSource};
                DownloadTask *hubTask = [[DownloadManager shared] beginTaskWithName:depTitle type:DownloadTypeMod];
                NSURLSessionDownloadTask *task = [ModSourceService downloadVersion:bestVer ofMod:depVerMod progressBytes:^(float p, long long received, long long total) {
                    [[DownloadManager shared] updateProgressBytes:p received:received total:total forTask:hubTask];
                } completion:^(NSString *path, NSError *dlError) {
                    [[DownloadManager shared] completeTask:hubTask error:dlError];
                    if (path) {
                        [[NSFileManager defaultManager] createDirectoryAtPath:modsDir withIntermediateDirectories:YES attributes:nil error:nil];
                        [[NSFileManager defaultManager] removeItemAtPath:targetPath error:nil];
                        [[NSFileManager defaultManager] moveItemAtPath:path toPath:targetPath error:nil];
                        [self recordDependencyProjectId:depProjectId
                                                  title:depTitle
                                          versionNumber:depVersionNumber
                                               filename:targetPath.lastPathComponent
                                                iconURL:depIcon
                                                 source:depSource
                                              mcVersion:mcVersion
                                                 loader:targetLoader];
                    }
                    if (completion) completion();
                }];
                [hubTask setCancelBlock:^{
                    [task cancel];
                }];
                if (task) [weakSelf.dependencyInstallTasks addObject:task];
            });
        }];
    }];
}

- (void)installMainMod:(NSDictionary *)version downloadMod:(NSDictionary *)downloadMod {
    NSString *filename = [version[@"filename"] isKindOfClass:[NSString class]] ? version[@"filename"] : @"mod.jar";
    NSString *versionKey = [[InstalledModsManager shared] versionKeyForCurrentProfile];
    NSString *mcVersion = VersionDirectoryManager.shared.currentProfile.mcVersion ?: [VersionProfile cleanMinecraftVersion:versionKey];
    
    __weak typeof(self) weakSelf = self;
    // Close the dependency-phase overlay; the main download lives in the
    // top-bar hub from here on.
    dispatch_async(dispatch_get_main_queue(), ^{
        [_dependencyOverlay dismiss];
        _dependencyOverlay = nil;
    });

    DownloadTask *hubTask = [[DownloadManager shared] beginTaskWithName:(downloadMod[@"title"] ?: filename) type:DownloadTypeMod];
    [hubTask setCancelBlock:^{
        for (NSURLSessionDownloadTask *t in weakSelf.dependencyInstallTasks) [t cancel];
    }];

    NSURLSessionDownloadTask *task = [ModSourceService downloadVersion:version ofMod:downloadMod progressBytes:^(float p, long long received, long long total) {
        [[DownloadManager shared] updateProgressBytes:p received:received total:total forTask:hubTask];
    } completion:^(NSString *path, NSError *dlError) {
        [[DownloadManager shared] completeTask:hubTask error:dlError];
        if (!path) return;
        NSString *modsDir = [VersionDirectoryManager.shared modsPathForVersion:versionKey];
        NSString *targetPath = [modsDir stringByAppendingPathComponent:filename];
        if (![targetPath hasSuffix:@".jar"]) targetPath = [targetPath stringByAppendingPathExtension:@"jar"];
        [[NSFileManager defaultManager] createDirectoryAtPath:modsDir withIntermediateDirectories:YES attributes:nil error:nil];
        [[NSFileManager defaultManager] removeItemAtPath:targetPath error:nil];
        NSError *moveError = nil;
        [[NSFileManager defaultManager] moveItemAtPath:path toPath:targetPath error:&moveError];
        if (moveError == nil) {
            NSString *dlType = [downloadMod[@"project_type"] isKindOfClass:[NSString class]] ? downloadMod[@"project_type"] : @"mod";
            NSString *dlSource = [ModSourceService isCurseForgeMod:downloadMod] ? @"curseforge" : @"modrinth";
            NSString *dlCat = [[InstalledModsManager shared] categoryForProjectType:dlType];
            NSString *dlLoader = [VersionDirectoryManager.shared.currentProfile.modLoader lowercaseString] ?: @"";
            NSString *dlIcon = [downloadMod[@"icon_url"] isKindOfClass:[NSString class]] ? downloadMod[@"icon_url"] : @"";
            [[InstalledModsManager shared] recordProjectId:downloadMod[@"project_id"]
                                                     title:downloadMod[@"title"]
                                            versionNumber:version[@"version_number"]
                                                  filename:targetPath.lastPathComponent
                                                   iconURL:dlIcon
                                                    source:dlSource
                                                  category:dlCat
                                                 mcVersion:mcVersion
                                                    loader:dlLoader
                                               projectType:dlType
                                                   profile:nil];
        }
    }];
    if (task) [_dependencyInstallTasks addObject:task];
}

- (void)downloadModOnly:(NSDictionary *)version downloadMod:(NSDictionary *)downloadMod {
    NSString *filename = [version[@"filename"] isKindOfClass:[NSString class]] ? version[@"filename"] : @"mod.jar";

    NSString *downloadsPath = VersionDirectoryManager.shared.downloadsPath;
    [[NSFileManager defaultManager] createDirectoryAtPath:downloadsPath withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *targetPath = [downloadsPath stringByAppendingPathComponent:filename];

    DownloadProgressOverlay *overlay = [DownloadProgressOverlay showInView:self.view title:localize(@"progress.downloading_mod", nil)];
    [overlay updateProgress:0 message:localize(@"progress.msg.downloading", nil)];

    __weak typeof(self) weakSelf = self;
    [overlay setCancelBlock:^{
        [weakSelf.currentDownloadTask cancel];
        weakSelf.currentDownloadTask = nil;
    }];
    weakSelf.currentDownloadTask = [ModSourceService downloadVersion:version ofMod:downloadMod progress:^(float p) {
        [overlay updateProgress:p message:[NSString stringWithFormat:localize(@"progress.msg.dl_name", nil), filename]];
    } completion:^(NSString *dlPath, NSError *error) {
        if (dlPath) {
            [[NSFileManager defaultManager] removeItemAtPath:targetPath error:nil];
            [[NSFileManager defaultManager] moveItemAtPath:dlPath toPath:targetPath error:nil];
            [overlay finishWithMessage:localize(@"common.downloaded_done", nil)];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                [overlay dismiss];
                showDialog(localize(@"Downloaded", nil), [NSString stringWithFormat:localize(@"common.saved_to_downloads", nil), filename]);
            });
        } else {
            [overlay finishWithMessage:localize(@"common.failed", nil)];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1.0 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                [overlay dismiss];
            });
        }
    }];
}

- (UIView *)witchTourTargetViewForIdentifier:(NSString *)identifier {
    if ([identifier isEqualToString:@"mod.search"]) return _searchBar;
    if ([identifier isEqualToString:@"mod.source"]) return _sourceControl.hidden ? nil : _sourceControl;
    if ([identifier isEqualToString:@"mod.allMods"]) return _allModsBtn;
    if ([identifier isEqualToString:@"mod.list"]) return (_tableView.hidden || _tableView.alpha <= 0.05) ? nil : _tableView;
    return nil;
}

- (void)dealloc {
    [_timeoutTimer invalidate];
    [_currentDownloadTask cancel];
    for (NSURLSessionDownloadTask *task in _dependencyInstallTasks) {
        [task cancel];
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
@end
