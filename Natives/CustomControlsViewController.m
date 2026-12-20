#import "CustomControlsViewController.h"
#import "AmethystGlassControl.h"
#import "FileListViewController.h"
#import "LauncherPreferences.h"
#import "ios_uikit_bridge.h"
#import "AppSheet.h"
#import "AmethystBlurView.h"
#import "CustomButton.h"
#import "HapticManager.h"
#import "ThemeManager.h"

#import "customcontrols/ControlDrawer.h"
#import "customcontrols/ControlJoystick.h"
#import "customcontrols/ControlLayoutConverter.h"
#import "customcontrols/CustomControlsUtils.h"

#include "glfw_keycodes.h"
#include "utils.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@implementation ControlHandleView
// Nothing
@end

@interface CustomControlsViewController () <UIGestureRecognizerDelegate, UIPopoverPresentationControllerDelegate, UIDocumentPickerDelegate>{
}

@property(nonatomic) NSString* currentFileName;
@property(nonatomic) CGRect selectedPoint;
@property(nonatomic) UINavigationBar* navigationBar;

@end

@implementation CustomControlsViewController
#define isInGame [self.presentingViewController respondsToSelector:@selector(loadCustomControls)]

- (void)viewDidLoad
{
    [super viewDidLoad];
    [self.undoManager removeAllActions];
    self.view.backgroundColor = [UIColor colorWithWhite:0.2 alpha:0.5];
    isControlModifiable = YES;

    [self setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    [self setNeedsUpdateOfHomeIndicatorAutoHidden];

    UIEdgeInsets insets = UIApplication.sharedApplication.windows.firstObject.safeAreaInsets;

    UILabel *guideLabel = [[UILabel alloc] initWithFrame:self.view.frame];
    guideLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    guideLabel.numberOfLines = 0;
    guideLabel.textAlignment = NSTextAlignmentCenter;
    guideLabel.textColor = UIColor.whiteColor;
    guideLabel.text = localize(@"custom_controls.hint", nil);
    [self.view addSubview:guideLabel]; 

    self.ctrlView = [[ControlLayout alloc] initWithFrame:getSafeArea(self.view.frame)];
    self.ctrlView.layer.borderColor = UIColor.labelColor.CGColor;
    [self.view addSubview:self.ctrlView];

    // Prepare the navigation bar for safe area customization
    UINavigationItem *navigationItem = [[UINavigationItem alloc] init];
    UISegmentedControl *segmentedControl = [[UISegmentedControl alloc] initWithItems:@[@"None", @"Default", @"Custom"]];
    [segmentedControl addTarget:self action:@selector(changeSafeAreaSelection:) forControlEvents:UIControlEventValueChanged];
    [segmentedControl setEnabled:(insets.left+insets.right)>0 forSegmentAtIndex:1];
    [self loadSafeAreaSelectionFor:segmentedControl];
    navigationItem.titleView = segmentedControl;
    navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(actionMenuSafeAreaCancel)];
    navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(actionMenuSafeAreaDone)];
    self.navigationBar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, 44.0)];
    self.navigationBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.navigationBar.hidden = YES;
    self.navigationBar.items = @[navigationItem];
    self.navigationBar.translucent = YES;
    [self.view addSubview:self.navigationBar];

    CGFloat buttonScale = getPrefFloat(@"control.button_scale") / 100.0;

    self.resizeView = [[ControlHandleView alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
    self.resizeView.backgroundColor = self.view.tintColor;
    self.resizeView.layer.cornerRadius = self.resizeView.frame.size.width / 2;
    self.resizeView.clipsToBounds = YES;
    self.resizeView.hidden = YES;
    [self.resizeView addGestureRecognizer:[[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(onTouch:)]];
    [self.view addSubview:self.resizeView];

    UIPanGestureRecognizer *panGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panControlArea:)];
    panGesture.delegate = self;
    panGesture.maximumNumberOfTouches = 1;
    [self.ctrlView addGestureRecognizer:panGesture];

    UIPinchGestureRecognizer *pinchGesture = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(pinchControlArea:)];
    pinchGesture.delegate = self;
    [self.ctrlView addGestureRecognizer:pinchGesture];

    UILongPressGestureRecognizer *longpressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(showControlPopover:)];
    longpressGesture.minimumPressDuration = 0.5;
    [self.ctrlView addGestureRecognizer:longpressGesture];
    NSString *fileName = self.getDefaultCtrl();
    self.currentFileName = [fileName stringByDeletingPathExtension];
    [self loadControlFile:fileName];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    isControlModifiable = NO;
    if (isInGame) {
        [self.presentingViewController performSelector:@selector(loadCustomControls)];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)sender shouldReceiveTouch:(UITouch *)touch {
    return sender.view != self.view || !CGRectContainsPoint(self.resizeView.frame, [sender locationInView:self.view]);
}
/*
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)sender shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}
*/
- (void)panControlArea:(UIPanGestureRecognizer *)sender {
    static CGPoint previous;
    if (sender.state == UIGestureRecognizerStateBegan) {
        [self setButtonMenuVisibleForView:nil];
        self.resizeView.hidden = self.ctrlView.layer.borderWidth == 0;
        self.resizeView.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner;
        previous = [sender locationInView:self.view];
        return;
    } else if (self.navigationBar.hidden) {
        return;
    }

    CGPoint current = [sender locationInView:self.view];

    CGRect rect = self.ctrlView.frame;
    rect.origin.x = clamp(rect.origin.x + current.x - previous.x, 0, self.view.frame.size.width - rect.size.width);
    rect.origin.y = clamp(rect.origin.y + current.y - previous.y, 0, self.view.frame.size.height - rect.size.height);
    self.ctrlView.frame = rect;

    self.resizeView.frame = CGRectMake(CGRectGetMaxX(self.ctrlView.frame) - self.resizeView.frame.size.width, CGRectGetMaxY(self.ctrlView.frame) - self.resizeView.frame.size.height, self.resizeView.frame.size.width, self.resizeView.frame.size.height);

    previous = current;
}

- (void)pinchControlArea:(UIPinchGestureRecognizer *)sender {
    if (sender.numberOfTouches < 2 || self.navigationBar.hidden) {
        return;
    }

    static CGPoint previous;
    CGPoint current = [sender locationInView:self.view];
    if (sender.state == UIGestureRecognizerStateBegan) {
        previous = current;
        return;
    }

    self.ctrlView.frame = CGRectMake(
        clamp(self.ctrlView.frame.origin.x + current.x - previous.x, 0, self.view.frame.size.width - self.ctrlView.frame.size.width),
        clamp(self.ctrlView.frame.origin.y + current.y - previous.y, 0, self.view.frame.size.height - self.ctrlView.frame.size.height),
        clamp(self.ctrlView.frame.size.width * sender.scale, self.view.frame.size.width / 2, self.view.frame.size.width),
        clamp(self.ctrlView.frame.size.height * sender.scale, self.view.frame.size.height / 2, self.view.frame.size.height)
    );
    self.resizeView.frame = CGRectMake(CGRectGetMaxX(self.ctrlView.frame), CGRectGetMaxY(self.ctrlView.frame), self.resizeView.frame.size.width, self.resizeView.frame.size.height);

    previous = current;

    sender.scale = 1.0;
}

- (void)loadControlFile:(NSString *)file {
    [self.ctrlView loadControlFile:file];
    for (ControlButton *button in self.ctrlView.subviews) {
        [button addGestureRecognizer:[[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(showControlPopover:)]];
        [button addGestureRecognizer:[[UIPanGestureRecognizer alloc]
            initWithTarget:self action:@selector(onTouch:)]];
    }
}

- (void)viewDidLayoutSubviews {
    if (self.navigationBar.hidden) {
        self.ctrlView.frame = getSafeArea(self.view.frame);
    }

    // Update dynamic position for each view
    for (UIView *view in self.ctrlView.subviews) {
        if ([view isKindOfClass:[ControlButton class]]) {
            [(ControlButton *)view update];
        }
    }
}

- (void)changeSafeAreaSelection:(UISegmentedControl *)sender {
    switch (sender.selectedSegmentIndex) {
        case 0:
            self.ctrlView.frame = self.view.frame;
            break;
        case 1:
            self.ctrlView.frame = UIEdgeInsetsInsetRect(self.view.frame, getDefaultSafeArea());
            break;
        case 2:
            self.ctrlView.frame = getSafeArea(self.view.frame);
            break;
    }
    self.ctrlView.userInteractionEnabled = sender.selectedSegmentIndex == 2;
    self.resizeView.hidden = sender.selectedSegmentIndex != 2;
}

- (void)loadSafeAreaSelectionFor:(UISegmentedControl *)control {
    if (CGRectEqualToRect(self.ctrlView.frame, UIScreen.mainScreen.bounds)) {
        control.selectedSegmentIndex = 0;
    } else {
        control.selectedSegmentIndex = !CGRectEqualToRect(self.ctrlView.frame, UIEdgeInsetsInsetRect(self.view.frame, getDefaultSafeArea())) + 1;
    }
}

- (void)showControlPopover:(UIGestureRecognizer *)sender {
    self.currentGesture = sender;

    if (sender.state != UIGestureRecognizerStateBegan &&
        sender.state != UIGestureRecognizerStateEnded) {
        return;
    }

    UIMenuController *menuController = [UIMenuController sharedMenuController];

    if (![sender.view isKindOfClass:[ControlButton class]]) {
        UIMenuItem *actionExit = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.exit", nil) action:@selector(actionMenuExit)];
        UIMenuItem *actionSave = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.save", nil) action:@selector(actionMenuSave)];
        UIMenuItem *actionLoad = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.load", nil) action:@selector(actionMenuLoad)];
        UIMenuItem *actionImport = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.import", nil) action:@selector(actionMenuImport)];
        UIMenuItem *actionExport = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.export", nil) action:@selector(actionMenuExport)];
        UIMenuItem *actionSafeArea = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.safe_area", nil) action:@selector(actionMenuSafeArea)];
        UIMenuItem *actionAddButton = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.add_button", nil) action:@selector(actionMenuAddButton)];
        UIMenuItem *actionAddDrawer = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.add_drawer", nil) action:@selector(actionMenuAddDrawer)];
        UIMenuItem *actionAddJoystick = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.control_menu.add_joystick", nil) action:@selector(actionMenuAddJoystick)];
        [menuController setMenuItems:@[actionExit, actionSave, actionLoad, actionImport, actionExport, actionSafeArea, actionAddButton, actionAddDrawer, actionAddJoystick]];

        CGPoint point = [sender locationInView:sender.view];
        self.selectedPoint = CGRectMake(point.x, point.y, 1.0, 1.0);
    } else {
        UIMenuItem *actionEdit = [[UIMenuItem alloc] initWithTitle:localize(@"Edit", nil) action:@selector(actionMenuBtnEdit)];
        UIMenuItem *actionCopy = [[UIMenuItem alloc] initWithTitle:localize(@"Copy", nil) action:@selector(actionMenuBtnCopy)];
        UIMenuItem *actionDelete = [[UIMenuItem alloc] initWithTitle:localize(@"Remove", nil) action:@selector(actionMenuBtnDelete)];
        if ([sender.view isKindOfClass:[ControlDrawer class]]) {
            UIMenuItem *actionAddSubButton = [[UIMenuItem alloc] initWithTitle:localize(@"custom_controls.button_menu.add_subbutton", nil) action:@selector(actionMenuAddSubButton)];
            [menuController setMenuItems:@[actionEdit, actionCopy, actionDelete, actionAddSubButton]];
        } else {
            [menuController setMenuItems:@[actionEdit, actionCopy, actionDelete]];
        }
        self.selectedPoint = sender.view.bounds;
    }

    if (sender.view != self.ctrlView) {
        [self.ctrlView becomeFirstResponder];
    }
    [sender.view becomeFirstResponder];

    self.resizeView.hidden = sender.view == self.ctrlView;
    [self setButtonMenuVisibleForView:sender.view];
}

- (void)actionMenuExit {
    if (self.undoManager.canUndo) {
        [self actionMenuSaveWithExit:YES];
        return;
    }
    [self dismissViewControllerAnimated:!isInGame completion:nil];
}

- (void)actionMenuSaveWithExit:(BOOL)exit {
    if (exit) {
        [AppSheet showOptionsWithTitle:localize(@"custom_controls.control_menu.save", nil)
                               message:localize(@"custom_controls.control_menu.exit.warn", nil)
                               options:@[
            @{@"title": localize(@"OK", nil), @"icon": @"square.and.arrow.down"},
            @{@"title": localize(@"custom_controls.control_menu.discard_changes", nil), @"icon": @"trash", @"destructive": @YES},
        ] selectedIndex:NSNotFound selection:^(NSInteger idx) {
            if (idx == 0) [self promptSaveNameWithExit:YES];
            else [self dismissViewControllerAnimated:!isInGame completion:nil];
        }];
        return;
    }
    [self promptSaveNameWithExit:NO];
}

- (NSDictionary *)currentInfo {
    NSDictionary *info = self.ctrlView.layoutDictionary[@"info"];
    return [info isKindOfClass:NSDictionary.class] ? info : nil;
}

- (NSString *)infoStringForKey:(NSString *)key {
    id value = [self currentInfo][key];
    if ([value isKindOfClass:NSDictionary.class] && [value[@"default"] isKindOfClass:NSString.class]) {
        return value[@"default"];
    }
    if ([value isKindOfClass:NSString.class]) {
        return value;
    }
    return nil;
}

- (void)setInfoWithName:(NSString *)name author:(NSString *)author description:(NSString *)description {
    NSDictionary *existing = [self currentInfo];
    NSMutableDictionary *info = existing ? [existing mutableCopy] : [NSMutableDictionary dictionary];

    NSArray * (^queueFor)(NSString *) = ^NSArray *(NSString *key) {
        id value = existing[key];
        if ([value isKindOfClass:NSDictionary.class] && [value[@"matchQueue"] isKindOfClass:NSArray.class]) {
            return value[@"matchQueue"];
        }
        return @[];
    };

    info[@"name"] = @{@"default": name ?: @"", @"matchQueue": queueFor(@"name")};
    info[@"author"] = @{@"default": author ?: @"", @"matchQueue": queueFor(@"author")};
    info[@"description"] = @{@"default": description ?: @"", @"matchQueue": queueFor(@"description")};
    info[@"versionCode"] = [info[@"versionCode"] isKindOfClass:NSNumber.class] ? info[@"versionCode"] : @0;
    info[@"versionName"] = [info[@"versionName"] isKindOfClass:NSString.class] ? info[@"versionName"] : @"";

    self.ctrlView.layoutDictionary[@"info"] = info;
}

- (NSDictionary *)zalithLayoutFromCurrentState {
    NSMutableDictionary *buttonFrames = [NSMutableDictionary dictionary];
    NSMutableDictionary *joystickFrames = [NSMutableDictionary dictionary];
    NSArray *controlList = self.ctrlView.layoutDictionary[@"mControlDataList"] ?: @[];
    NSArray *joystickList = self.ctrlView.layoutDictionary[@"mJoystickDataList"] ?: @[];

    for (UIView *view in self.ctrlView.subviews) {
        if (![view isKindOfClass:ControlButton.class]) continue;
        ControlButton *button = (ControlButton *)view;

        // The frames are keyed by the position of the button in the layout,
        // as the button dictionary itself changes while it is edited.
        if ([button isKindOfClass:ControlJoystick.class]) {
            NSUInteger index = [joystickList indexOfObjectIdenticalTo:button.properties];
            if (index != NSNotFound) {
                joystickFrames[[NSString stringWithFormat:@"joystick:%lu", (unsigned long)index]] = [NSValue valueWithCGRect:button.frame];
            }
            continue;
        }
        if ([button isKindOfClass:ControlSubButton.class] || [button isKindOfClass:ControlDrawer.class]) continue;
        NSUInteger index = [controlList indexOfObjectIdenticalTo:button.properties];
        if (index != NSNotFound) {
            buttonFrames[[NSString stringWithFormat:@"button:%lu", (unsigned long)index]] = [NSValue valueWithCGRect:button.frame];
        }
    }

    return [ControlLayoutConverter zalithLayoutFromInternal:self.ctrlView.layoutDictionary
                                               buttonFrames:buttonFrames
                                             joystickFrames:joystickFrames
                                                 screenSize:self.ctrlView.bounds.size];
}

- (BOOL)writeCurrentLayoutToFile:(NSString *)name error:(NSError **)error {
    id payload = self.ctrlView.layoutDictionary;
    if (self.ctrlView.sourceSyntax == ControlLayoutSyntaxZalith) {
        payload = [self zalithLayoutFromCurrentState];
    }
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingPrettyPrinted error:error];
    if (jsonData == nil) return NO;
    return [jsonData writeToFile:amethyst_control_path([NSString stringWithFormat:@"%@.json", name]) options:NSDataWritingAtomic error:error];
}

- (void)promptSaveNameWithExit:(BOOL)exit {
    [AppSheet showPrompt3WithTitle:localize(@"custom_controls.control_menu.save", nil)
                           message:exit ? localize(@"custom_controls.control_menu.exit.warn", nil) : @""
                      placeholder1:@"Name"
                      placeholder2:localize(@"custom_controls.save.field.author", nil)
                      placeholder3:localize(@"custom_controls.save.field.description", nil)
                      initialText1:self.currentFileName
                      initialText2:[self infoStringForKey:@"author"]
                      initialText3:[self infoStringForKey:@"description"]
                        onConfirm:^(NSString *name, NSString *author, NSString *description) {
        name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (name.length == 0) {
            showDialog(localize(@"Error", nil), localize(@"custom_controls.save.error.name", nil));
            return;
        }
        [self setInfoWithName:name author:author description:description];

        NSError *error;
        if (![self writeCurrentLayoutToFile:name error:&error]) {
            showDialog(localize(@"custom_controls.control_menu.save.error.write", nil), error.localizedDescription);
            return;
        }

        if (exit) {
            [self dismissViewControllerAnimated:!isInGame completion:nil];
        }

        self.currentFileName = name;
        // Saving under a new name must also make that layout the active one,
        // otherwise the launcher keeps using the previous map and the edits
        // appear to be lost on the next start.
        if (self.setDefaultCtrl) {
            self.setDefaultCtrl([NSString stringWithFormat:@"%@.json", name]);
        }
        [self.undoManager removeAllActions];
    }];
}

- (void)actionMenuSave {
    [self actionMenuSaveWithExit:NO];
}

- (void)actionOpenFilePicker:(void (^)(NSString *name))handler {
    FileListViewController *vc = [[FileListViewController alloc] init];
    vc.listPath = amethyst_control_dir(nil);
    vc.whenItemSelected = handler;
    vc.confirmDeleteBeforeRemoving = YES;
    vc.whenDelete = ^(NSString *path) {
        NSString *deletedName = [[path lastPathComponent] stringByDeletingPathExtension];
        NSString *defaultName = self.getDefaultCtrl() ?: @"default.json";
        if ([[defaultName stringByDeletingPathExtension] isEqualToString:deletedName]) {
            self.setDefaultCtrl(@"default.json");
        }
        if ([deletedName isEqualToString:self.currentFileName]) {
            if (![[NSFileManager defaultManager] fileExistsAtPath:amethyst_control_path(@"default.json")]) {
                generateAndSaveDefaultControl();
            }
            self.currentFileName = @"default";
            [self loadControlFile:@"default.json"];
            self.setDefaultCtrl(@"default.json");
            [self.undoManager removeAllActions];
        }
    };
    vc.modalPresentationStyle = UIModalPresentationPopover;
    vc.preferredContentSize = CGSizeMake(350, 250);

    UIPopoverPresentationController *popoverController = [vc popoverPresentationController];
    popoverController.sourceView = self.view;
    popoverController.sourceRect = self.selectedPoint;
    popoverController.permittedArrowDirections = UIPopoverArrowDirectionAny;
    popoverController.delegate = self;
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)actionMenuLoad {
    [self actionOpenFilePicker:^void(NSString* name) {
        self.currentFileName = name;
        name = [NSString stringWithFormat:@"%@.json", name];
        [self loadControlFile:name];
        self.setDefaultCtrl(name);
    }];
}

- (NSString *)uniqueControlNameFrom:(NSString *)base {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *name = base;
    int i = 2;
    while ([fm fileExistsAtPath:amethyst_control_path([NSString stringWithFormat:@"%@.json", name])]) {
        name = [NSString stringWithFormat:@"%@ %d", base, i++];
    }
    return name;
}

- (void)finishImportWithName:(NSString *)name upgradeToZalith:(BOOL)upgrade {
    self.currentFileName = name;
    [self loadControlFile:[NSString stringWithFormat:@"%@.json", name]];
    self.setDefaultCtrl([NSString stringWithFormat:@"%@.json", name]);
    [self.undoManager removeAllActions];

    if (upgrade) {
        [self setInfoWithName:name author:[self infoStringForKey:@"author"] description:[self infoStringForKey:@"description"]];
        self.ctrlView.sourceSyntax = ControlLayoutSyntaxZalith;
        NSError *error;
        if (![self writeCurrentLayoutToFile:name error:&error]) {
            showDialog(localize(@"custom_controls.control_menu.save.error.write", nil), error.localizedDescription);
        }
    }
}

- (void)actionMenuImport {
    if (@available(iOS 14.0, *)) {
        UTType *jsonType = [UTType typeWithFilenameExtension:@"json"];
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[jsonType]];
        doc.delegate = self;
        doc.allowsMultipleSelection = NO;
        [self presentViewController:doc animated:YES completion:nil];
    } else {
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc]
            initWithDocumentTypes:@[@"public.json"] inMode:UIDocumentPickerModeImport];
        doc.delegate = self;
        [self presentViewController:doc animated:YES completion:nil];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    [controller dismissViewControllerAnimated:YES completion:nil];
    NSURL *url = urls.firstObject;
    if (!url) return;

    BOOL accessing = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:nil];
    if (accessing) [url stopAccessingSecurityScopedResource];

    if (data.length == 0) {
        showDialog(localize(@"Error", nil), localize(@"custom_controls.import.error.read", nil));
        return;
    }
    NSError *error;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    if (![parsed isKindOfClass:NSDictionary.class]) {
        showDialog(localize(@"Error", nil), localize(@"custom_controls.import.error.invalid", nil));
        return;
    }

    ControlLayoutSyntax syntax = [ControlLayoutConverter syntaxOfLayout:parsed];
    if (syntax == ControlLayoutSyntaxUnknown) {
        showDialog(localize(@"Error", nil), localize(@"custom_controls.import.error.invalid", nil));
        return;
    }

    NSString *baseName = [[url.lastPathComponent stringByDeletingPathExtension] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (baseName.length == 0) baseName = @"imported";

    if (syntax == ControlLayoutSyntaxZalith) {
        NSString *name = baseName;
        id infoName = parsed[@"info"][@"name"][@"default"];
        if ([infoName isKindOfClass:NSString.class] && [infoName length] > 0) {
            name = infoName;
        }
        name = [self uniqueControlNameFrom:name];
        [data writeToFile:amethyst_control_path([NSString stringWithFormat:@"%@.json", name]) options:NSDataWritingAtomic error:nil];
        [self finishImportWithName:name upgradeToZalith:NO];
        return;
    }

    NSString *name = [self uniqueControlNameFrom:baseName];
    [AppSheet showOptionsWithTitle:localize(@"custom_controls.import.prompt.title", nil)
                           message:localize(@"custom_controls.import.prompt.message", nil)
                           options:@[
        @{@"title": localize(@"custom_controls.import.prompt.upgrade", nil), @"icon": @"arrow.up.doc"},
        @{@"title": localize(@"custom_controls.import.prompt.keep", nil), @"icon": @"doc"},
    ] selectedIndex:NSNotFound selection:^(NSInteger idx) {
        [data writeToFile:amethyst_control_path([NSString stringWithFormat:@"%@.json", name]) options:NSDataWritingAtomic error:nil];
        [self finishImportWithName:name upgradeToZalith:(idx == 0)];
    }];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    [controller dismissViewControllerAnimated:YES completion:nil];
}

- (void)actionMenuExport {
    [self setInfoWithName:self.currentFileName author:[self infoStringForKey:@"author"] description:[self infoStringForKey:@"description"]];

    NSDictionary *zalith = [self zalithLayoutFromCurrentState];
    NSError *error;
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:zalith options:NSJSONWritingPrettyPrinted error:&error];
    if (jsonData == nil) {
        showDialog(localize(@"custom_controls.export.error", nil), error.localizedDescription);
        return;
    }
    NSString *fileName = [NSString stringWithFormat:@"%@.json", self.currentFileName.length > 0 ? self.currentFileName : @"control"];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:fileName];
    if (![jsonData writeToFile:path options:NSDataWritingAtomic error:&error]) {
        showDialog(localize(@"custom_controls.export.error", nil), error.localizedDescription);
        return;
    }

    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    UIPopoverPresentationController *popover = avc.popoverPresentationController;
    if (popover) {
        popover.sourceView = self.view;
        popover.sourceRect = self.selectedPoint;
    }
    [self presentViewController:avc animated:YES completion:nil];
}

- (void)actionMenuSafeArea {
    // Set _UIBarBackground alpha to 0.8
    self.navigationBar.subviews[0].alpha = 0.8;

    BOOL isCustom = ((UISegmentedControl *)self.navigationBar.items[0].titleView).selectedSegmentIndex == 2;

    self.navigationBar.hidden = !self.navigationBar.hidden;
    self.ctrlView.layer.borderWidth = self.navigationBar.hidden ? 0 : 2;
    self.ctrlView.userInteractionEnabled = self.navigationBar.hidden || isCustom;
    self.resizeView.frame = CGRectMake(CGRectGetMaxX(self.ctrlView.frame), CGRectGetMaxY(self.ctrlView.frame), self.resizeView.frame.size.width, self.resizeView.frame.size.height);
    self.resizeView.hidden = self.navigationBar.hidden || !isCustom;
    self.resizeView.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner;
    self.resizeView.target = nil;
}

- (void)actionMenuSafeAreaCancel {
    self.ctrlView.frame = getSafeArea(self.view.frame);
    [self actionMenuSafeArea];
}

- (void)actionMenuSafeAreaDone {
    setSafeArea(self.view.frame.size, self.ctrlView.frame);
    [self actionMenuSafeArea];
}

- (void)actionMenuAddButtonWithDrawer:(ControlDrawer *)drawer {
    NSMutableDictionary *dict = [[NSMutableDictionary alloc] init];
    dict[@"name"] = @"New";
    dict[@"keycodes"] = @[@0, @0, @0, @0].mutableCopy;
    dict[@"dynamicX"] = @"0";
    dict[@"dynamicY"] = @"0";
    dict[@"width"] = @(50.0);
    dict[@"height"] = @(50.0);
    dict[@"opacity"] = @(1);
    dict[@"cornerRadius"] = @(0);
    dict[@"bgColor"] = @(0x4d000000);
    ControlButton *button;
    if (drawer == nil) {
        dict[@"displayInGame"] = dict[@"displayInMenu"] = @YES;
        button = [ControlButton buttonWithProperties:dict];
        [self doAddButton:button atIndex:@([self.ctrlView.layoutDictionary[@"mControlDataList"] count])];
        [button snapAndAlignX:self.selectedPoint.origin.x-25.0 Y:self.selectedPoint.origin.y-25.0];
        [button update];
    } else {
        button = [ControlSubButton buttonWithProperties:dict];
        ((ControlSubButton *)button).parentDrawer = drawer;
        [self doAddButton:button atIndex:@(drawer.buttons.count)];
        [button snapAndAlignX:self.selectedPoint.origin.x-25.0 Y:self.selectedPoint.origin.y-25.0];
        [button update];
        [drawer syncButtons];
    }

    [button addGestureRecognizer:[[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(showControlPopover:)]];
    [button addGestureRecognizer:[[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(onTouch:)]];
}

- (void)actionMenuAddButton {
    [self actionMenuAddButtonWithDrawer:nil];
}

- (void)actionMenuAddDrawer {
    NSMutableDictionary *properties = [[NSMutableDictionary alloc] init];
    properties[@"name"] = @"New";
    properties[@"dynamicX"] = @"0";
    properties[@"dynamicY"] = @"0";
    properties[@"width"] = @(50.0);
    properties[@"height"] = @(50.0);
    properties[@"opacity"] = @(1);
    properties[@"cornerRadius"] = @(0);
    properties[@"bgColor"] = @(0x4d000000);
    properties[@"displayInGame"] = properties[@"displayInMenu"] = @YES;
    NSMutableDictionary *data = [[NSMutableDictionary alloc] init];
    data[@"orientation"] = @"FREE";
    data[@"properties"] = properties;
    data[@"buttonProperties"] = [[NSMutableArray alloc] init];
    ControlDrawer *button = [ControlDrawer buttonWithData:data];
    [self doAddButton:button atIndex:@([self.ctrlView.layoutDictionary[@"mDrawerDataList"] count])];
    [button snapAndAlignX:self.selectedPoint.origin.x-25.0 Y:self.selectedPoint.origin.y-25.0];
    [button update];

    [button addGestureRecognizer:[[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(showControlPopover:)]];
    [button addGestureRecognizer:[[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(onTouch:)]];
}

- (void)actionMenuAddSubButton {
    self.selectedPoint = CGRectMake(self.currentGesture.view.frame.origin.x + 25.0, self.currentGesture.view.frame.origin.y + 25.0, 1.0, 1.0);
    [self actionMenuAddButtonWithDrawer:(ControlDrawer *)self.currentGesture.view];
}

- (void)actionMenuAddJoystick {
    NSMutableDictionary *dict = [[NSMutableDictionary alloc] init];
    dict[@"dynamicX"] = @"0";
    dict[@"dynamicY"] = @"0";
    dict[@"width"] = @(100.0);
    dict[@"height"] = @(100.0);
    dict[@"opacity"] = @(1);
    dict[@"bgColor"] = @(0x4d000000);
    dict[@"strokeColor"] = @(0xffffffff);
    dict[@"displayInGame"] = dict[@"displayInMenu"] = @YES;
    dict[@"forwardLock"] = @NO;
    dict[@"mode"] = @"movement";
    dict[@"keyUp"] = @(GLFW_KEY_W);
    dict[@"keyDown"] = @(GLFW_KEY_S);
    dict[@"keyLeft"] = @(GLFW_KEY_A);
    dict[@"keyRight"] = @(GLFW_KEY_D);
    dict[@"sprintKey"] = @(GLFW_KEY_LEFT_CONTROL);
    dict[@"sprintThreshold"] = @(0.8);
    dict[@"sprintTapCount"] = @2;
    dict[@"autoSprintResume"] = @YES;
    dict[@"menuMode"] = @"mouse";
    dict[@"menuKeyUp"] = @(GLFW_KEY_DPAD_UP);
    dict[@"menuKeyDown"] = @(GLFW_KEY_DPAD_DOWN);
    dict[@"menuKeyLeft"] = @(GLFW_KEY_DPAD_LEFT);
    dict[@"menuKeyRight"] = @(GLFW_KEY_DPAD_RIGHT);
    dict[@"deadzone"] = @(0.35);
    dict[@"cameraSensitivity"] = @(100);
    dict[@"invertY"] = @NO;
    ControlJoystick *button = [ControlJoystick buttonWithProperties:dict];
    [self doAddButton:button atIndex:@([self.ctrlView.layoutDictionary[@"mJoystickDataList"] count])];
    [button snapAndAlignX:self.selectedPoint.origin.x-25.0 Y:self.selectedPoint.origin.y-25.0];
    [button update];
    [button addGestureRecognizer:[[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(showControlPopover:)]];
    [button addGestureRecognizer:[[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(onTouch:)]];
}

- (void)actionMenuBtnCopy {
    ControlButton *sourceButton = (ControlButton *)self.currentGesture.view;
    [self doCopyButton:sourceButton];
}

- (void)actionMenuBtnDelete {
    self.resizeView.hidden = YES;
    ControlButton *button = (ControlButton *)self.currentGesture.view;
    [self doRemoveButton:button];
}

- (void)actionMenuBtnEdit {
    CCMenuViewController *vc = [[CCMenuViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    vc.preferredContentSize = self.view.frame.size;
    if (![self.currentGesture isKindOfClass:[UILongPressGestureRecognizer class]]) {
        vc.targetButton = (ControlButton *)self.currentGesture.view;
    }
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)setButtonMenuVisibleForView:(UIView *)view {
    self.resizeView.layer.maskedCorners = kCALayerMaxXMaxYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner;
    self.resizeView.target = (ControlButton *)view;
    UIMenuController *menuController = [UIMenuController sharedMenuController];
    if (view) {
        [menuController showMenuFromView:view rect:self.selectedPoint];
    } else {
        [menuController hideMenu];
    }
    
    if (view) {
        CGPoint origin = [self.ctrlView convertPoint:view.frame.origin toView:self.view];
        self.resizeView.frame = CGRectMake(origin.x + view.frame.size.width, origin.y + view.frame.size.height, self.resizeView.frame.size.width, self.resizeView.frame.size.height);
    }
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return getPrefBool(@"debug.debug_hide_home_indicator");
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (void)onTouchAreaHandleView:(UIPanGestureRecognizer *)sender {
    if (sender.state != UIGestureRecognizerStateChanged) return;
    CGPoint translation = [sender translationInView:sender.view];

    // Perform safe area resize
    CGRect targetFrame = self.ctrlView.frame;
    targetFrame.size.width += translation.x;
    targetFrame.size.height += translation.y;
    self.ctrlView.frame = targetFrame;

    // Keep track of handle view location
    targetFrame = self.resizeView.frame;
    targetFrame.origin.x = CGRectGetMaxX(self.ctrlView.frame) - targetFrame.size.width;
    targetFrame.origin.y = CGRectGetMaxY(self.ctrlView.frame) - targetFrame.size.height;
    self.resizeView.frame = targetFrame;

    [sender setTranslation:CGPointZero inView:sender.view];
}

- (void)onTouchButtonHandleView:(UIPanGestureRecognizer *)sender {
    static CGRect origButtonRect;

    CGPoint translation = [sender translationInView:sender.view];
    CGFloat width, height;

    switch (sender.state) {
        case UIGestureRecognizerStateBegan: {
            // Save old button frame
            origButtonRect = self.resizeView.target.frame;
        } break;
        case UIGestureRecognizerStateChanged: {
            // Perform button resize
            width = MAX(10, [self.resizeView.target.properties[@"width"] floatValue] + translation.x);
            height = MAX(10, [self.resizeView.target.properties[@"height"] floatValue] + translation.y);
            self.resizeView.target.properties[@"width"] = @(width);
            self.resizeView.target.properties[@"height"] = @(height);
            [self.resizeView.target update];
            [sender setTranslation:CGPointZero inView:sender.view];

            // Keep track of handle view location
            self.resizeView.frame = CGRectMake(CGRectGetMaxX(self.resizeView.target.frame), CGRectGetMaxY(self.resizeView.target.frame),
                self.resizeView.frame.size.width, self.resizeView.frame.size.height);
        } break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateEnded: {
            [self doMoveOrResizeButton:self.resizeView.target from:origButtonRect to:self.resizeView.target.frame];
        } break;
        default: break;
    }
}

- (void)onTouch:(UIPanGestureRecognizer *)sender {
    static CGRect origButtonRect;

    if ([sender.view isKindOfClass:ControlHandleView.class]) {
        if (self.resizeView.target == nil) {
            [self onTouchAreaHandleView:sender];
        } else if ([self.resizeView.target isKindOfClass:ControlButton.class]) {
            [self onTouchButtonHandleView:sender];
        }
        return;
    }

    CGPoint translation = [sender translationInView:sender.view];

    ControlButton *button = (ControlButton *)sender.view;
    if ([button isKindOfClass:ControlSubButton.class] &&
        ![((ControlSubButton *)button).parentDrawer.drawerData[@"orientation"] isEqualToString:@"FREE"]) return;

    switch (sender.state) {
        case UIGestureRecognizerStateBegan: {
            origButtonRect = button.frame;
            [self setButtonMenuVisibleForView:nil];
            self.resizeView.hidden = NO;
            self.resizeView.target = button;
        } break;
        case UIGestureRecognizerStateChanged: {
            //button.center = CGPointMake(button.center.x + translation.x, button.center.y + translation.y);
            [button snapAndAlignX:clamp(button.frame.origin.x+translation.x, 0, self.ctrlView.frame.size.width - button.frame.size.width) Y:clamp(button.frame.origin.y+translation.y, 0, self.ctrlView.frame.size.height - button.frame.size.height)];
            [sender setTranslation:CGPointZero inView:button];
            self.resizeView.frame = CGRectMake(CGRectGetMaxX(button.frame), CGRectGetMaxY(button.frame), self.resizeView.frame.size.width, self.resizeView.frame.size.height);
        } break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateEnded: {
            [self doMoveOrResizeButton:button from:origButtonRect to:button.frame];
        } break;
        default: break;
    }
}

#pragma mark - UIPopoverPresentationControllerDelegate
- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller traitCollection:(UITraitCollection *)traitCollection {
    return UIModalPresentationNone;
}

@end

#pragma mark - Key picker

@class CCKeyPickerViewController;

@protocol CCKeyPickerDelegate <NSObject>
- (void)keyPicker:(CCKeyPickerViewController *)picker didPickCode:(int)code;
@end

@interface CCKeyPickerViewController : UIViewController <UIPickerViewDataSource, UIPickerViewDelegate>
@property(nonatomic, weak) id<CCKeyPickerDelegate> delegate;
@property(nonatomic) NSArray<NSString *> *keyTitles;
@property(nonatomic) NSArray<NSNumber *> *keyCodes;
@property(nonatomic) int selectedCode;
@end

@implementation CCKeyPickerViewController {
    UIPickerView *_picker;
    UILabel *_pickerTitleLabel;
    UIToolbar *_pickerToolbar;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    _pickerTitleLabel = [[UILabel alloc] init];
    _pickerTitleLabel.text = localize(@"custom_controls.key_picker.title", nil);
    _pickerTitleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    _pickerTitleLabel.textAlignment = NSTextAlignmentCenter;
    _pickerTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_pickerTitleLabel];

    _picker = [[UIPickerView alloc] init];
    _picker.dataSource = self;
    _picker.delegate = self;
    _picker.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_picker];

    _pickerToolbar = [[UIToolbar alloc] init];
    _pickerToolbar.translatesAutoresizingMaskIntoConstraints = NO;
    _pickerToolbar.translucent = NO;
    UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(actionCancel)];
    UIBarButtonItem *flexible = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(actionDone)];
    _pickerToolbar.items = @[cancel, flexible, done];
    [self.view addSubview:_pickerToolbar];

    [NSLayoutConstraint activateConstraints:@[
        [_pickerTitleLabel.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12.0],
        [_pickerTitleLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16.0],
        [_pickerTitleLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16.0],
        [_picker.topAnchor constraintEqualToAnchor:_pickerTitleLabel.bottomAnchor constant:8.0],
        [_picker.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_picker.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_pickerToolbar.topAnchor constraintEqualToAnchor:_picker.bottomAnchor],
        [_pickerToolbar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_pickerToolbar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_pickerToolbar.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [_pickerToolbar.heightAnchor constraintEqualToConstant:44.0],
    ]];

    if (self.keyCodes.count > 0) {
        NSUInteger row = [self.keyCodes indexOfObject:@(self.selectedCode)];
        if (row != NSNotFound) {
            [_picker selectRow:row inComponent:0 animated:NO];
        }
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applyPickerTheme)
                                                 name:ThemeDidChangeNotification
                                               object:nil];
    [self applyPickerTheme];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)applyPickerTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.overrideUserInterfaceStyle = theme.interfaceStyle;
    self.view.backgroundColor = theme.backgroundColor;
    _pickerTitleLabel.textColor = theme.primaryTextColor;
    _picker.overrideUserInterfaceStyle = theme.interfaceStyle;
    _picker.backgroundColor = UIColor.clearColor;
    _pickerToolbar.barTintColor = theme.topBarBackgroundColor;
    _pickerToolbar.tintColor = theme.accentColor;
    [_picker reloadAllComponents];
}

- (void)actionCancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)actionDone {
    NSInteger row = [_picker selectedRowInComponent:0];
    int code = 0;
    if (row >= 0 && row < (NSInteger)self.keyCodes.count) {
        code = self.keyCodes[row].intValue;
    }
    [self.delegate keyPicker:self didPickCode:code];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView *)pickerView {
    return 1;
}

- (NSInteger)pickerView:(UIPickerView *)pickerView numberOfRowsInComponent:(NSInteger)component {
    return self.keyTitles.count;
}

- (NSString *)pickerView:(UIPickerView *)pickerView titleForRow:(NSInteger)row forComponent:(NSInteger)component {
    return self.keyTitles[row];
}

- (UIView *)pickerView:(UIPickerView *)pickerView viewForRow:(NSInteger)row forComponent:(NSInteger)component reusingView:(UIView *)view {
    UILabel *label = (UILabel *)view;
    if (![label isKindOfClass:UILabel.class]) {
        label = [[UILabel alloc] init];
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.5;
        label.textAlignment = NSTextAlignmentCenter;
    }
    label.textColor = ThemeManager.shared.primaryTextColor;
    label.text = [self pickerView:pickerView titleForRow:row forComponent:component];
    return label;
}

@end

#pragma mark - Stacked setting cell

@interface CCStackedCell : UITableViewCell
@property(nonatomic, readonly) UILabel *titleLabel;
@property(nonatomic, readonly) UILabel *valueLabel;
- (void)setControl:(UIView *)control;
- (void)applyTheme;
@end

@implementation CCStackedCell {
    UIView *_control;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = [UIFont systemFontOfSize:15.0];
        _titleLabel.numberOfLines = 1;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];

        _valueLabel = [[UILabel alloc] init];
        _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
        _valueLabel.textAlignment = NSTextAlignmentRight;
        _valueLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_valueLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12.0],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16.0],
            [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_valueLabel.leadingAnchor constant:-8.0],
            [_valueLabel.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_valueLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16.0],
        ]];
    }
    return self;
}

- (void)setControl:(UIView *)control {
    if (_control) {
        [_control removeFromSuperview];
        _control = nil;
    }
    if (!control) return;
    _control = control;
    control.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:control];
    [NSLayoutConstraint activateConstraints:@[
        [control.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:8.0],
        [control.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16.0],
        [control.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16.0],
        [control.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12.0],
    ]];
}

- (void)applyTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.backgroundColor = theme.cardBackgroundColor;
    self.titleLabel.textColor = theme.primaryTextColor;
    self.valueLabel.textColor = theme.accentColor;
}

@end

#pragma mark - CCMenuViewController

typedef NS_ENUM(NSInteger, CCMenuSection) {
    CCMenuSectionGeneral,
    CCMenuSectionMapping,
    CCMenuSectionBehavior,
    CCMenuSectionAppearance,
    CCMenuSectionVisibility,
    CCMenuSectionJoystick,
    CCMenuSectionJoystickKeys,
    CCMenuSectionJoystickMenuKeys,
};

typedef NS_ENUM(NSInteger, CCGeneralRow) {
    CCGeneralRowName,
    CCGeneralRowSize,
    CCGeneralRowOrientation,
};

typedef NS_ENUM(NSInteger, CCBehaviorRow) {
    CCBehaviorRowToggleable,
    CCBehaviorRowMousePass,
    CCBehaviorRowSwipeable,
};

typedef NS_ENUM(NSInteger, CCAppearanceRow) {
    CCAppearanceRowBackground,
    CCAppearanceRowStrokeWidth,
    CCAppearanceRowStrokeColor,
    CCAppearanceRowCornerRadius,
    CCAppearanceRowOpacity,
};

typedef NS_ENUM(NSInteger, CCJoystickRow) {
    CCJoystickRowMode,
    CCJoystickRowDeadzone,
    CCJoystickRowSprintThreshold,
    CCJoystickRowSprintKey,
    CCJoystickRowSprintTaps,
    CCJoystickRowAutoSprintResume,
    CCJoystickRowMenuMode,
    CCJoystickRowForwardLock,
    CCJoystickRowCameraSensitivity,
    CCJoystickRowInvertY,
};

typedef NS_ENUM(NSInteger, CCSwitchTag) {
    CCSwitchTagToggleable = 100,
    CCSwitchTagMousePass,
    CCSwitchTagSwipeable,
    CCSwitchTagForwardLock,
    CCSwitchTagInvertY,
    CCSwitchTagAutoSprintResume,
};

typedef NS_ENUM(NSInteger, CCSegmentTag) {
    CCSegmentTagOrientation = 200,
    CCSegmentTagVisibility,
    CCSegmentTagJoystickMode,
    CCSegmentTagJoystickSprintTaps,
    CCSegmentTagJoystickMenuMode,
};

typedef NS_ENUM(NSInteger, CCTextFieldTag) {
    CCTextFieldTagName = 300,
    CCTextFieldTagWidth,
    CCTextFieldTagHeight,
};

typedef NS_ENUM(NSInteger, CCSliderTag) {
    CCSliderTagStrokeWidth = 400,
    CCSliderTagCornerRadius,
    CCSliderTagOpacity,
    CCSliderTagDeadzone,
    CCSliderTagSprintThreshold,
    CCSliderTagCameraSensitivity,
};

typedef NS_ENUM(NSInteger, CCColorWellTag) {
    CCColorWellTagBackground = 500,
    CCColorWellTagStroke,
};

#define VISIBILITY_ALWAYS 0
#define VISIBILITY_IN_GAME 1
#define VISIBILITY_IN_MENU 2

@interface CCMenuViewController () <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, CCKeyPickerDelegate>

@property(nonatomic) NSMutableArray *keyCodeMap, *keyValueMap;
@property(nonatomic) NSMutableDictionary *oldProperties;
@property(nonatomic) NSArray<NSNumber *> *sections;
@property(nonatomic) NSArray<NSString *> *orientationValues;

@property(nonatomic) UITableView *tableView;
@property(nonatomic) UIView *cardView;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *subtitleLabel;
@property(nonatomic) UIView *headerSeparator;
@property(nonatomic) UITextField *activeTextField;
@property(nonatomic) NSString *activeJoystickKeyProperty;
@property(nonatomic) NSInteger activeMappingSlot;
@property(nonatomic) NSString *oldOrientation;
@property(nonatomic) NSArray<NSString *> *joystickKeyTitles;
@property(nonatomic) NSArray<NSNumber *> *joystickKeyCodes;

@end

@implementation CCMenuViewController

// Takes a snapshot of the properties to be able to restore them on cancel.
// The keycodes are copied deeply, as they are edited in place.
- (NSMutableDictionary *)snapshotOfProperties:(NSMutableDictionary *)properties {
    NSMutableDictionary *snapshot = [properties mutableCopy];
    NSArray *keycodes = properties[@"keycodes"];
    if ([keycodes isKindOfClass:NSArray.class]) {
        NSMutableArray *copiedKeycodes = [NSMutableArray arrayWithCapacity:keycodes.count];
        for (id keycode in keycodes) {
            [copiedKeycodes addObject:[keycode copy]];
        }
        snapshot[@"keycodes"] = copiedKeycodes;
    }
    return snapshot;
}

// The keycodes are always indexed from 0 to 3, so the array must hold at
// least 4 entries.
- (NSMutableArray *)targetKeycodes {
    id raw = self.targetButton.properties[@"keycodes"];
    NSMutableArray *keycodes;
    if ([raw isKindOfClass:NSMutableArray.class]) {
        keycodes = raw;
    } else if ([raw isKindOfClass:NSArray.class]) {
        keycodes = [raw mutableCopy];
    } else {
        keycodes = [NSMutableArray array];
    }
    self.targetButton.properties[@"keycodes"] = keycodes;
    while (keycodes.count < 4) {
        [keycodes addObject:@0];
    }
    return keycodes;
}

#pragma mark - View lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    self.modalPresentationCapturesStatusBarAppearance = YES;
    self.view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.4];

    self.keyCodeMap = [NSMutableArray array];
    self.keyValueMap = [NSMutableArray array];
    initKeycodeTable(self.keyCodeMap, self.keyValueMap);
    self.orientationValues = @[@"DOWN", @"LEFT", @"UP", @"RIGHT", @"FREE"];

    NSMutableArray<NSString *> *joystickTitles = [NSMutableArray array];
    NSMutableArray<NSNumber *> *joystickCodes = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.keyCodeMap.count && i < self.keyValueMap.count; i++) {
        NSNumber *code = self.keyValueMap[i];
        if (code.intValue < 0) continue;
        [joystickTitles addObject:self.keyCodeMap[i]];
        [joystickCodes addObject:code];
    }
    self.joystickKeyTitles = joystickTitles;
    self.joystickKeyCodes = joystickCodes;

    if (![self isDrawer] && ![self isJoystick]) {
        [self targetKeycodes];
    }
    self.oldProperties = [self snapshotOfProperties:self.targetButton.properties];
    self.activeMappingSlot = NSNotFound;
    if ([self isDrawer]) {
        self.oldOrientation = ((ControlDrawer *)self.targetButton).drawerData[@"orientation"];
    }

    [self rebuildSections];
    [self buildCard];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(themeDidChange)
                                                 name:ThemeDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillChangeFrame:)
                                                 name:UIKeyboardWillChangeFrameNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillHide:)
                                                 name:UIKeyboardWillHideNotification
                                               object:nil];

    [self applyTheme];
    [self updateSubtitle];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.cardView.alpha = 0.0;
    self.cardView.transform = CGAffineTransformMakeScale(0.96, 0.96);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0.4 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.cardView.alpha = 1.0;
        self.cardView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return ThemeManager.shared.isDarkMode ? UIStatusBarStyleLightContent : UIStatusBarStyleDarkContent;
}

#pragma mark - UI construction

- (void)buildCard {
    self.cardView = [[UIView alloc] init];
    self.cardView.translatesAutoresizingMaskIntoConstraints = NO;
    self.cardView.layer.cornerRadius = 22.0;
    self.cardView.layer.borderWidth = 1.0;
    self.cardView.clipsToBounds = YES;
    [self.view addSubview:self.cardView];
    [AmethystBlurView installInView:self.cardView];

    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cardView addSubview:header];

    self.titleLabel = [[UILabel alloc] init];
    self.titleLabel.text = localize(@"custom_controls.settings.title", nil);
    self.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:self.titleLabel];

    self.subtitleLabel = [[UILabel alloc] init];
    self.subtitleLabel.font = [UIFont systemFontOfSize:13.0];
    self.subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:self.subtitleLabel];

    CustomButton *cancelButton = [[CustomButton alloc] initWithStyle:CustomButtonStyleGhost title:localize(@"Cancel", nil)];
    cancelButton.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    [cancelButton addTarget:self action:@selector(actionEditCancel) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:cancelButton];

    CustomButton *doneButton = [[CustomButton alloc] initWithStyle:CustomButtonStylePrimary title:localize(@"Done", nil)];
    doneButton.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    [doneButton addTarget:self action:@selector(actionEditFinish) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:doneButton];

    self.headerSeparator = [[UIView alloc] init];
    self.headerSeparator.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cardView addSubview:self.headerSeparator];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52.0;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.cardView addSubview:self.tableView];

    NSLayoutConstraint *cardWidth = [self.cardView.widthAnchor constraintEqualToAnchor:self.view.widthAnchor constant:-32.0];
    cardWidth.priority = 999;
    NSLayoutConstraint *cardHeight = [self.cardView.heightAnchor constraintEqualToAnchor:self.view.heightAnchor constant:-96.0];
    cardHeight.priority = 750;

    [NSLayoutConstraint activateConstraints:@[
        [self.cardView.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.cardView.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        cardWidth,
        [self.cardView.widthAnchor constraintLessThanOrEqualToConstant:560.0],
        [self.cardView.widthAnchor constraintGreaterThanOrEqualToConstant:280.0],
        cardHeight,
        [self.cardView.heightAnchor constraintLessThanOrEqualToConstant:720.0],
        [self.cardView.heightAnchor constraintGreaterThanOrEqualToConstant:280.0],

        [header.topAnchor constraintEqualToAnchor:self.cardView.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:self.cardView.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor],

        [self.titleLabel.topAnchor constraintEqualToAnchor:header.topAnchor constant:16.0],
        [self.titleLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:20.0],
        [self.titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:cancelButton.leadingAnchor constant:-12.0],
        [self.subtitleLabel.topAnchor constraintEqualToAnchor:self.titleLabel.bottomAnchor constant:2.0],
        [self.subtitleLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:20.0],
        [self.subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:cancelButton.leadingAnchor constant:-12.0],
        [self.subtitleLabel.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-16.0],

        [cancelButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [cancelButton.heightAnchor constraintEqualToConstant:34.0],
        [cancelButton.widthAnchor constraintGreaterThanOrEqualToConstant:64.0],
        [doneButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [doneButton.heightAnchor constraintEqualToConstant:34.0],
        [doneButton.widthAnchor constraintGreaterThanOrEqualToConstant:64.0],
        [doneButton.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16.0],
        [cancelButton.trailingAnchor constraintEqualToAnchor:doneButton.leadingAnchor constant:-8.0],

        [self.headerSeparator.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [self.headerSeparator.leadingAnchor constraintEqualToAnchor:self.cardView.leadingAnchor],
        [self.headerSeparator.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor],
        [self.headerSeparator.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],

        [self.tableView.topAnchor constraintEqualToAnchor:self.headerSeparator.bottomAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.cardView.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.cardView.bottomAnchor],
    ]];
}

- (void)applyTheme {
    ThemeManager *theme = ThemeManager.shared;
    self.overrideUserInterfaceStyle = theme.interfaceStyle;
    self.cardView.backgroundColor = theme.backgroundColor;
    self.cardView.layer.borderColor = [theme.separatorColor colorWithAlphaComponent:0.6].CGColor;
    self.titleLabel.textColor = theme.primaryTextColor;
    self.subtitleLabel.textColor = theme.secondaryTextColor;
    self.headerSeparator.backgroundColor = theme.separatorColor;
    self.tableView.separatorColor = theme.separatorColor;
    self.tableView.backgroundColor = UIColor.clearColor;
    self.view.tintColor = theme.accentColor;
    [self.tableView reloadData];
}

- (void)themeDidChange {
    [self applyTheme];
}

- (void)updateSubtitle {
    self.subtitleLabel.text = [self controlDisplayName];
}

- (NSString *)controlDisplayName {
    NSString *name = self.targetButton.properties[@"name"];
    if (![self isJoystick] && [name isKindOfClass:NSString.class] && name.length > 0) {
        return name;
    }
    if ([self isJoystick]) {
        return localize(@"custom_controls.settings.type.joystick", nil);
    }
    if ([self isDrawer]) {
        return localize(@"custom_controls.settings.type.drawer", nil);
    }
    return localize(@"custom_controls.settings.type.button", nil);
}

- (BOOL)isJoystick {
    return [self.targetButton isKindOfClass:ControlJoystick.class];
}

- (BOOL)isDrawer {
    return [self.targetButton isKindOfClass:ControlDrawer.class];
}

- (BOOL)isSubButton {
    return [self.targetButton isKindOfClass:ControlSubButton.class];
}

- (BOOL)showsSize {
    if (![self isSubButton]) return YES;
    ControlSubButton *subButton = (ControlSubButton *)self.targetButton;
    return [subButton.parentDrawer.drawerData[@"orientation"] isEqualToString:@"FREE"];
}

- (void)rebuildSections {
    NSMutableArray<NSNumber *> *sections = [NSMutableArray array];
    if ([self rowsForSectionId:CCMenuSectionGeneral].count > 0) {
        [sections addObject:@(CCMenuSectionGeneral)];
    }
    if (![self isDrawer] && ![self isJoystick]) {
        [sections addObject:@(CCMenuSectionMapping)];
    }
    if (![self isJoystick]) {
        [sections addObject:@(CCMenuSectionBehavior)];
    }
    [sections addObject:@(CCMenuSectionAppearance)];
    [sections addObject:@(CCMenuSectionVisibility)];
    if ([self isJoystick]) {
        [sections addObject:@(CCMenuSectionJoystick)];
        if (![ControlJoystick isCameraMode:self.targetButton.properties]) {
            [sections addObject:@(CCMenuSectionJoystickKeys)];
        }
        if ([ControlJoystick isMenuKeysMode:self.targetButton.properties]) {
            [sections addObject:@(CCMenuSectionJoystickMenuKeys)];
        }
    }
    self.sections = sections;
}

#pragma mark - Table model

- (CCMenuSection)sectionIdForIndex:(NSInteger)index {
    return [self.sections[index] integerValue];
}

- (NSArray<NSNumber *> *)rowsForSectionId:(CCMenuSection)section {
    switch (section) {
        case CCMenuSectionGeneral: {
            NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
            if (![self isJoystick]) {
                [rows addObject:@(CCGeneralRowName)];
            }
            if ([self showsSize]) {
                [rows addObject:@(CCGeneralRowSize)];
            }
            if ([self isDrawer]) {
                [rows addObject:@(CCGeneralRowOrientation)];
            }
            return rows;
        }
        case CCMenuSectionMapping:
            return @[@0, @1, @2, @3];
        case CCMenuSectionBehavior:
            return @[@(CCBehaviorRowToggleable), @(CCBehaviorRowMousePass), @(CCBehaviorRowSwipeable)];
        case CCMenuSectionAppearance: {
            NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObjects:
                @(CCAppearanceRowBackground),
                @(CCAppearanceRowStrokeWidth),
                @(CCAppearanceRowStrokeColor), nil];
            if (![self isJoystick]) {
                [rows addObject:@(CCAppearanceRowCornerRadius)];
            }
            [rows addObject:@(CCAppearanceRowOpacity)];
            return rows;
        }
        case CCMenuSectionVisibility:
            return @[@0];
        case CCMenuSectionJoystick: {
            NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(CCJoystickRowMode)];
            if ([ControlJoystick isCameraMode:self.targetButton.properties]) {
                [rows addObject:@(CCJoystickRowCameraSensitivity)];
                [rows addObject:@(CCJoystickRowInvertY)];
            } else {
                [rows addObject:@(CCJoystickRowDeadzone)];
                [rows addObject:@(CCJoystickRowSprintThreshold)];
                [rows addObject:@(CCJoystickRowSprintKey)];
                [rows addObject:@(CCJoystickRowSprintTaps)];
                [rows addObject:@(CCJoystickRowAutoSprintResume)];
                [rows addObject:@(CCJoystickRowForwardLock)];
            }
            [rows addObject:@(CCJoystickRowMenuMode)];
            return rows;
        }
        case CCMenuSectionJoystickKeys:
            return @[@0, @1, @2, @3];
        case CCMenuSectionJoystickMenuKeys:
            return @[@0, @1, @2, @3];
    }
    return @[];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)sectionIndex {
    return [self rowsForSectionId:[self sectionIdForIndex:sectionIndex]].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)sectionIndex {
    switch ([self sectionIdForIndex:sectionIndex]) {
        case CCMenuSectionGeneral:
            return localize(@"custom_controls.section.general", nil);
        case CCMenuSectionMapping:
            return localize(@"custom_controls.button_edit.mapping", nil);
        case CCMenuSectionBehavior:
            return localize(@"custom_controls.section.behavior", nil);
        case CCMenuSectionAppearance:
            return localize(@"custom_controls.section.appearance", nil);
        case CCMenuSectionVisibility:
            return localize(@"custom_controls.button_edit.visibility", nil);
        case CCMenuSectionJoystick:
            return localize(@"custom_controls.section.joystick", nil);
        case CCMenuSectionJoystickKeys:
            return localize(@"custom_controls.button_edit.joystick_direction_keys", nil);
        case CCMenuSectionJoystickMenuKeys:
            return localize(@"custom_controls.button_edit.joystick_menu_keys", nil);
    }
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 32.0;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 10.0;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    if ([view isKindOfClass:UITableViewHeaderFooterView.class]) {
        UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
        header.textLabel.textColor = ThemeManager.shared.secondaryTextColor;
        header.textLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    }
}

#pragma mark - Cells

- (void)styleInlineCell:(UITableViewCell *)cell {
    ThemeManager *theme = ThemeManager.shared;
    cell.backgroundColor = theme.cardBackgroundColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.0];
    cell.textLabel.textColor = theme.primaryTextColor;
    cell.detailTextLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.textColor = theme.accentColor;
    cell.tintColor = theme.accentColor;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIView *selected = [[UIView alloc] init];
    selected.backgroundColor = [theme.accentColor colorWithAlphaComponent:0.12];
    cell.selectedBackgroundView = selected;
}

- (UITableViewCell *)inlineCellInTableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"inline"];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"inline"];
    }
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.detailTextLabel.text = nil;
    [self styleInlineCell:cell];
    return cell;
}

- (CCStackedCell *)stackedCellInTableView:(UITableView *)tableView {
    CCStackedCell *cell = [tableView dequeueReusableCellWithIdentifier:@"stacked"];
    if (cell == nil) {
        cell = [[CCStackedCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"stacked"];
    }
    [cell applyTheme];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)styleTextField:(UITextField *)field {
    ThemeManager *theme = ThemeManager.shared;
    field.font = [UIFont systemFontOfSize:15.0];
    field.textColor = theme.primaryTextColor;
    field.tintColor = theme.accentColor;
    field.backgroundColor = [theme.separatorColor colorWithAlphaComponent:0.35];
    field.layer.cornerRadius = 8.0;
    field.clipsToBounds = YES;
    field.keyboardAppearance = theme.isDarkMode ? UIKeyboardAppearanceDark : UIKeyboardAppearanceLight;
    field.delegate = self;
    UIView *pad = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 34)];
    field.rightView = pad;
    field.rightViewMode = UITextFieldViewModeAlways;
}

- (void)styleSegmentedControl:(UISegmentedControl *)control {
    ThemeManager *theme = ThemeManager.shared;
    control.selectedSegmentTintColor = theme.accentColor;
    [control setTitleTextAttributes:@{NSForegroundColorAttributeName: theme.buttonTextColor} forState:UIControlStateSelected];
    [control setTitleTextAttributes:@{NSForegroundColorAttributeName: theme.primaryTextColor} forState:UIControlStateNormal];
}

- (UIToolbar *)keyboardToolbar {
    ThemeManager *theme = ThemeManager.shared;
    UIToolbar *toolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    toolbar.barTintColor = theme.topBarBackgroundColor;
    toolbar.tintColor = theme.accentColor;
    toolbar.translucent = NO;
    UIBarButtonItem *flexible = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissKeyboard)];
    toolbar.items = @[flexible, done];
    return toolbar;
}

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

- (UITableViewCell *)nameCellInTableView:(UITableView *)tableView {
    UITableViewCell *cell = [self inlineCellInTableView:tableView];
    cell.textLabel.text = localize(@"custom_controls.button_edit.name", nil);

    UITextField *field = [[UITextField alloc] initWithFrame:CGRectMake(0, 0, 170, 34)];
    field.tag = CCTextFieldTagName;
    NSString *name = self.targetButton.properties[@"name"];
    field.text = [name isKindOfClass:NSString.class] ? name : @"";
    field.placeholder = localize(@"custom_controls.button_edit.name", nil);
    field.textAlignment = NSTextAlignmentRight;
    field.autocapitalizationType = UITextAutocapitalizationTypeWords;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.returnKeyType = UIReturnKeyDone;
    [self styleTextField:field];
    [field addTarget:self action:@selector(textFieldEditingChanged:) forControlEvents:UIControlEventEditingChanged];
    cell.accessoryView = field;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (UITableViewCell *)sizeCellInTableView:(UITableView *)tableView {
    CCStackedCell *cell = [self stackedCellInTableView:tableView];
    cell.titleLabel.text = localize(@"custom_controls.button_edit.size", nil);
    cell.valueLabel.text = nil;

    UITextField *widthField = [[UITextField alloc] init];
    widthField.tag = CCTextFieldTagWidth;
    widthField.text = [NSString stringWithFormat:@"%g", [self.targetButton.properties[@"width"] doubleValue]];
    widthField.placeholder = @"W";
    widthField.accessibilityLabel = localize(@"custom_controls.button_edit.width", nil);
    widthField.textAlignment = NSTextAlignmentCenter;
    widthField.keyboardType = UIKeyboardTypeDecimalPad;
    widthField.inputAccessoryView = [self keyboardToolbar];
    widthField.font = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightMedium];
    widthField.adjustsFontSizeToFitWidth = YES;
    widthField.minimumFontSize = 10.0;
    [self styleTextField:widthField];
    widthField.rightView = nil;
    [widthField addTarget:self action:@selector(textFieldEditingChanged:) forControlEvents:UIControlEventEditingChanged];

    UILabel *times = [[UILabel alloc] init];
    times.text = @"×";
    times.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    times.textAlignment = NSTextAlignmentCenter;
    times.textColor = ThemeManager.shared.secondaryTextColor;
    [times.widthAnchor constraintEqualToConstant:16.0].active = YES;

    UITextField *heightField = [[UITextField alloc] init];
    heightField.tag = CCTextFieldTagHeight;
    heightField.text = [NSString stringWithFormat:@"%g", [self.targetButton.properties[@"height"] doubleValue]];
    heightField.placeholder = @"H";
    heightField.accessibilityLabel = localize(@"custom_controls.button_edit.height", nil);
    heightField.textAlignment = NSTextAlignmentCenter;
    heightField.keyboardType = UIKeyboardTypeDecimalPad;
    heightField.inputAccessoryView = [self keyboardToolbar];
    heightField.font = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightMedium];
    heightField.adjustsFontSizeToFitWidth = YES;
    heightField.minimumFontSize = 10.0;
    [self styleTextField:heightField];
    heightField.rightView = nil;
    [heightField addTarget:self action:@selector(textFieldEditingChanged:) forControlEvents:UIControlEventEditingChanged];

    [widthField.heightAnchor constraintEqualToConstant:34.0].active = YES;
    [heightField.heightAnchor constraintEqualToConstant:34.0].active = YES;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[widthField, times, heightField]];
    [widthField.widthAnchor constraintEqualToAnchor:heightField.widthAnchor].active = YES;
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.spacing = 8.0;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *container = [[UIView alloc] init];
    [container addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:container.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [container.heightAnchor constraintEqualToConstant:34.0],
    ]];
    [cell setControl:container];
    return cell;
}

- (UITableViewCell *)orientationCellInTableView:(UITableView *)tableView {
    CCStackedCell *cell = [self stackedCellInTableView:tableView];
    cell.titleLabel.text = localize(@"custom_controls.button_edit.orientation", nil);
    cell.valueLabel.text = nil;

    UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:self.orientationValues];
    control.tag = CCSegmentTagOrientation;
    NSString *current = ((ControlDrawer *)self.targetButton).drawerData[@"orientation"];
    NSInteger index = [self.orientationValues indexOfObject:current];
    control.selectedSegmentIndex = index == NSNotFound ? 0 : index;
    [control addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    [self styleSegmentedControl:control];
    [cell setControl:control];
    return cell;
}

- (UITableViewCell *)mappingCellForRow:(NSInteger)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [self inlineCellInTableView:tableView];
    int code = [[self targetKeycodes][row] intValue];
    cell.textLabel.text = [NSString stringWithFormat:localize(@"custom_controls.button_edit.slot_format", nil), (int)row + 1];
    cell.detailTextLabel.text = [ControlJoystick displayNameForKeycode:code];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (UITableViewCell *)behaviorCellForRow:(CCBehaviorRow)row tableView:(UITableView *)tableView {
    NSString *title = @"";
    NSString *key = @"";
    CCSwitchTag tag = CCSwitchTagToggleable;
    switch (row) {
        case CCBehaviorRowToggleable:
            title = localize(@"custom_controls.button_edit.toggleable", nil);
            key = @"isToggle";
            tag = CCSwitchTagToggleable;
            break;
        case CCBehaviorRowMousePass:
            title = localize(@"custom_controls.button_edit.mouse_pass", nil);
            key = @"passThruEnabled";
            tag = CCSwitchTagMousePass;
            break;
        case CCBehaviorRowSwipeable:
            title = localize(@"custom_controls.button_edit.swipeable", nil);
            key = @"isSwipeable";
            tag = CCSwitchTagSwipeable;
            break;
    }

    UITableViewCell *cell = [self inlineCellInTableView:tableView];
    cell.textLabel.text = title;
    UISwitch *toggle = [[AmethystSwitch alloc] init];
    toggle.tag = tag;
    toggle.onTintColor = ThemeManager.shared.accentColor;
    [toggle setOn:[self.targetButton.properties[key] boolValue] animated:NO];
    [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (UIColorWell *)colorWellWithTag:(CCColorWellTag)tag color:(int)argb {
    UIColorWell *well = [[UIColorWell alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
    well.tag = tag;
    well.selectedColor = convertARGB2UIColor(argb);
    [well addTarget:self action:@selector(colorWellChanged:) forControlEvents:UIControlEventValueChanged];
    return well;
}

- (CCStackedCell *)sliderCellWithTitle:(NSString *)title
                                   tag:(CCSliderTag)tag
                              minValue:(CGFloat)minValue
                              maxValue:(CGFloat)maxValue
                                 value:(CGFloat)value
                            valueLabel:(NSString *)valueLabel
                             tableView:(UITableView *)tableView {
    CCStackedCell *cell = [self stackedCellInTableView:tableView];
    cell.titleLabel.text = title;
    cell.valueLabel.text = valueLabel;

    UISlider *slider = [[AmethystSlider alloc] init];
    slider.tag = tag;
    slider.minimumValue = minValue;
    slider.maximumValue = MAX(maxValue, minValue + 1.0);
    slider.value = value;
    slider.continuous = YES;
    slider.minimumTrackTintColor = ThemeManager.shared.accentColor;
    [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [cell setControl:slider];
    return cell;
}

- (UITableViewCell *)appearanceCellForRow:(CCAppearanceRow)row tableView:(UITableView *)tableView {
    NSMutableDictionary *properties = self.targetButton.properties;
    switch (row) {
        case CCAppearanceRowBackground: {
            UITableViewCell *cell = [self inlineCellInTableView:tableView];
            cell.textLabel.text = localize(@"custom_controls.button_edit.bg_color", nil);
            cell.accessoryView = [self colorWellWithTag:CCColorWellTagBackground color:[properties[@"bgColor"] intValue]];
            return cell;
        }
        case CCAppearanceRowStrokeWidth: {
            CGFloat maxValue = MAX([properties[@"width"] doubleValue], [properties[@"height"] doubleValue]) / 2.0;
            return [self sliderCellWithTitle:localize(@"custom_controls.button_edit.stroke_width", nil)
                                         tag:CCSliderTagStrokeWidth
                                    minValue:0.0
                                    maxValue:maxValue
                                       value:[properties[@"strokeWidth"] intValue]
                                  valueLabel:[NSString stringWithFormat:@"%d", [properties[@"strokeWidth"] intValue]]
                                   tableView:tableView];
        }
        case CCAppearanceRowStrokeColor: {
            UITableViewCell *cell = [self inlineCellInTableView:tableView];
            cell.textLabel.text = localize(@"custom_controls.button_edit.stroke_color", nil);
            cell.accessoryView = [self colorWellWithTag:CCColorWellTagStroke color:[properties[@"strokeColor"] intValue]];
            return cell;
        }
        case CCAppearanceRowCornerRadius: {
            return [self sliderCellWithTitle:localize(@"custom_controls.button_edit.corner_radius", nil)
                                         tag:CCSliderTagCornerRadius
                                    minValue:0.0
                                    maxValue:100.0
                                       value:[properties[@"cornerRadius"] intValue]
                                  valueLabel:[NSString stringWithFormat:@"%d%%", [properties[@"cornerRadius"] intValue]]
                                   tableView:tableView];
        }
        case CCAppearanceRowOpacity: {
            return [self sliderCellWithTitle:localize(@"custom_controls.button_edit.opacity", nil)
                                         tag:CCSliderTagOpacity
                                    minValue:1.0
                                    maxValue:100.0
                                       value:[properties[@"opacity"] doubleValue] * 100.0
                                  valueLabel:[NSString stringWithFormat:@"%d%%", (int)round([properties[@"opacity"] doubleValue] * 100.0)]
                                   tableView:tableView];
        }
    }
    return [self inlineCellInTableView:tableView];
}

- (UITableViewCell *)visibilityCellInTableView:(UITableView *)tableView {
    CCStackedCell *cell = [self stackedCellInTableView:tableView];
    cell.titleLabel.text = localize(@"custom_controls.button_edit.visibility", nil);
    cell.valueLabel.text = nil;

    UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[
        localize(@"Always", nil),
        localize(@"In game", nil),
        localize(@"In menu", nil)]];
    control.tag = CCSegmentTagVisibility;
    BOOL displayInGame = [self.targetButton.properties[@"displayInGame"] boolValue];
    BOOL displayInMenu = [self.targetButton.properties[@"displayInMenu"] boolValue];
    if (displayInGame && displayInMenu) {
        control.selectedSegmentIndex = VISIBILITY_ALWAYS;
    } else if (displayInGame) {
        control.selectedSegmentIndex = VISIBILITY_IN_GAME;
    } else if (displayInMenu) {
        control.selectedSegmentIndex = VISIBILITY_IN_MENU;
    } else {
        control.selectedSegmentIndex = UISegmentedControlNoSegment;
    }
    [control addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    [self styleSegmentedControl:control];
    [cell setControl:control];
    return cell;
}

- (int)joystickFallbackKeycodeForProperty:(NSString *)property {
    if ([property isEqualToString:@"keyUp"]) return GLFW_KEY_W;
    if ([property isEqualToString:@"keyDown"]) return GLFW_KEY_S;
    if ([property isEqualToString:@"keyLeft"]) return GLFW_KEY_A;
    if ([property isEqualToString:@"keyRight"]) return GLFW_KEY_D;
    if ([property isEqualToString:@"sprintKey"]) return GLFW_KEY_LEFT_CONTROL;
    if ([property isEqualToString:@"menuKeyUp"]) return GLFW_KEY_DPAD_UP;
    if ([property isEqualToString:@"menuKeyDown"]) return GLFW_KEY_DPAD_DOWN;
    if ([property isEqualToString:@"menuKeyLeft"]) return GLFW_KEY_DPAD_LEFT;
    if ([property isEqualToString:@"menuKeyRight"]) return GLFW_KEY_DPAD_RIGHT;
    return 0;
}

- (UITableViewCell *)switchCellWithTitle:(NSString *)title tag:(CCSwitchTag)tag key:(NSString *)key tableView:(UITableView *)tableView {
    return [self switchCellWithTitle:title tag:tag key:key fallback:NO tableView:tableView];
}

- (UITableViewCell *)switchCellWithTitle:(NSString *)title tag:(CCSwitchTag)tag key:(NSString *)key fallback:(BOOL)fallback tableView:(UITableView *)tableView {
    UITableViewCell *cell = [self inlineCellInTableView:tableView];
    cell.textLabel.text = title;
    UISwitch *toggle = [[AmethystSwitch alloc] init];
    toggle.tag = tag;
    toggle.onTintColor = ThemeManager.shared.accentColor;
    [toggle setOn:[ControlJoystick boolForProperties:self.targetButton.properties key:key fallback:fallback] animated:NO];
    [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (UITableViewCell *)keyCellWithTitle:(NSString *)title code:(int)code tableView:(UITableView *)tableView {
    UITableViewCell *cell = [self inlineCellInTableView:tableView];
    cell.textLabel.text = title;
    cell.detailTextLabel.text = [ControlJoystick displayNameForKeycode:code];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (UITableViewCell *)joystickCellForRow:(CCJoystickRow)row tableView:(UITableView *)tableView {
    NSMutableDictionary *properties = self.targetButton.properties;
    switch (row) {
        case CCJoystickRowMode: {
            CCStackedCell *cell = [self stackedCellInTableView:tableView];
            cell.titleLabel.text = localize(@"custom_controls.button_edit.joystick_mode", nil);
            cell.valueLabel.text = nil;
            UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[
                localize(@"custom_controls.button_edit.joystick_mode.movement", nil),
                localize(@"custom_controls.button_edit.joystick_mode.camera", nil)]];
            control.tag = CCSegmentTagJoystickMode;
            control.selectedSegmentIndex = [ControlJoystick isCameraMode:properties] ? 1 : 0;
            [control addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
            [self styleSegmentedControl:control];
            [cell setControl:control];
            return cell;
        }
        case CCJoystickRowDeadzone: {
            CGFloat value = [ControlJoystick floatForProperties:properties key:@"deadzone" fallback:0.35] * 100.0;
            return [self sliderCellWithTitle:localize(@"custom_controls.button_edit.joystick_deadzone", nil)
                                         tag:CCSliderTagDeadzone
                                    minValue:0.0
                                    maxValue:95.0
                                       value:value
                                  valueLabel:[NSString stringWithFormat:@"%d%%", (int)round(value)]
                                   tableView:tableView];
        }
        case CCJoystickRowSprintThreshold: {
            CGFloat value = [ControlJoystick floatForProperties:properties key:@"sprintThreshold" fallback:0.8] * 100.0;
            return [self sliderCellWithTitle:localize(@"custom_controls.button_edit.joystick_sprint_threshold", nil)
                                         tag:CCSliderTagSprintThreshold
                                    minValue:0.0
                                    maxValue:100.0
                                       value:value
                                  valueLabel:[NSString stringWithFormat:@"%d%%", (int)round(value)]
                                   tableView:tableView];
        }
        case CCJoystickRowSprintKey: {
            int code = [ControlJoystick keycodeForProperties:properties key:@"sprintKey" fallback:GLFW_KEY_LEFT_CONTROL];
            return [self keyCellWithTitle:localize(@"custom_controls.button_edit.joystick_sprint_key", nil)
                                      code:code
                                 tableView:tableView];
        }
        case CCJoystickRowSprintTaps: {
            CCStackedCell *cell = [self stackedCellInTableView:tableView];
            cell.titleLabel.text = localize(@"custom_controls.button_edit.joystick_sprint_taps", nil);
            cell.valueLabel.text = nil;
            UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[
                localize(@"custom_controls.button_edit.joystick_sprint_taps.single", nil),
                localize(@"custom_controls.button_edit.joystick_sprint_taps.double", nil)]];
            control.tag = CCSegmentTagJoystickSprintTaps;
            int taps = [ControlJoystick keycodeForProperties:properties key:@"sprintTapCount" fallback:2];
            control.selectedSegmentIndex = taps >= 2 ? 1 : 0;
            [control addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
            [self styleSegmentedControl:control];
            [cell setControl:control];
            return cell;
        }
        case CCJoystickRowAutoSprintResume: {
            return [self switchCellWithTitle:localize(@"custom_controls.button_edit.joystick_auto_sprint_resume", nil)
                                         tag:CCSwitchTagAutoSprintResume
                                         key:@"autoSprintResume"
                                    fallback:YES
                                   tableView:tableView];
        }
        case CCJoystickRowMenuMode: {
            CCStackedCell *cell = [self stackedCellInTableView:tableView];
            cell.titleLabel.text = localize(@"custom_controls.button_edit.joystick_menu_mode", nil);
            cell.valueLabel.text = nil;
            UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[
                localize(@"custom_controls.button_edit.joystick_menu_mode.mouse", nil),
                localize(@"custom_controls.button_edit.joystick_menu_mode.keys", nil)]];
            control.tag = CCSegmentTagJoystickMenuMode;
            control.selectedSegmentIndex = [ControlJoystick isMenuKeysMode:properties] ? 1 : 0;
            [control addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
            [self styleSegmentedControl:control];
            [cell setControl:control];
            return cell;
        }
        case CCJoystickRowForwardLock: {
            return [self switchCellWithTitle:localize(@"custom_controls.button_edit.forward_lock", nil)
                                         tag:CCSwitchTagForwardLock
                                         key:@"forwardLock"
                                   tableView:tableView];
        }
        case CCJoystickRowCameraSensitivity: {
            CGFloat value = [ControlJoystick floatForProperties:properties key:@"cameraSensitivity" fallback:100.0];
            return [self sliderCellWithTitle:localize(@"custom_controls.button_edit.joystick_camera_sensitivity", nil)
                                         tag:CCSliderTagCameraSensitivity
                                    minValue:1.0
                                    maxValue:300.0
                                       value:value
                                  valueLabel:[NSString stringWithFormat:@"%d", (int)round(value)]
                                   tableView:tableView];
        }
        case CCJoystickRowInvertY: {
            return [self switchCellWithTitle:localize(@"custom_controls.button_edit.joystick_invert_y", nil)
                                         tag:CCSwitchTagInvertY
                                         key:@"invertY"
                                   tableView:tableView];
        }
    }
    return [self inlineCellInTableView:tableView];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    CCMenuSection section = [self sectionIdForIndex:indexPath.section];
    NSInteger row = indexPath.row;

    switch (section) {
        case CCMenuSectionGeneral: {
            CCGeneralRow rowId = [[self rowsForSectionId:section][row] integerValue];
            switch (rowId) {
                case CCGeneralRowName:
                    return [self nameCellInTableView:tableView];
                case CCGeneralRowSize:
                    return [self sizeCellInTableView:tableView];
                case CCGeneralRowOrientation:
                    return [self orientationCellInTableView:tableView];
            }
        }
        case CCMenuSectionMapping:
            return [self mappingCellForRow:row tableView:tableView];
        case CCMenuSectionBehavior: {
            CCBehaviorRow rowId = [[self rowsForSectionId:section][row] integerValue];
            return [self behaviorCellForRow:rowId tableView:tableView];
        }
        case CCMenuSectionAppearance: {
            CCAppearanceRow rowId = [[self rowsForSectionId:section][row] integerValue];
            return [self appearanceCellForRow:rowId tableView:tableView];
        }
        case CCMenuSectionVisibility:
            return [self visibilityCellInTableView:tableView];
        case CCMenuSectionJoystick: {
            CCJoystickRow rowId = [[self rowsForSectionId:section][row] integerValue];
            return [self joystickCellForRow:rowId tableView:tableView];
        }
        case CCMenuSectionJoystickKeys: {
            NSArray<NSString *> *titles = @[
                localize(@"custom_controls.button_edit.joystick_key_up", nil),
                localize(@"custom_controls.button_edit.joystick_key_down", nil),
                localize(@"custom_controls.button_edit.joystick_key_left", nil),
                localize(@"custom_controls.button_edit.joystick_key_right", nil)];
            NSArray<NSString *> *keys = @[@"keyUp", @"keyDown", @"keyLeft", @"keyRight"];
            int fallback = [self joystickFallbackKeycodeForProperty:keys[row]];
            int code = [ControlJoystick keycodeForProperties:self.targetButton.properties key:keys[row] fallback:fallback];
            return [self keyCellWithTitle:titles[row] code:code tableView:tableView];
        }
        case CCMenuSectionJoystickMenuKeys: {
            NSArray<NSString *> *titles = @[
                localize(@"custom_controls.button_edit.joystick_key_up", nil),
                localize(@"custom_controls.button_edit.joystick_key_down", nil),
                localize(@"custom_controls.button_edit.joystick_key_left", nil),
                localize(@"custom_controls.button_edit.joystick_key_right", nil)];
            NSArray<NSString *> *keys = @[@"menuKeyUp", @"menuKeyDown", @"menuKeyLeft", @"menuKeyRight"];
            int fallback = [self joystickFallbackKeycodeForProperty:keys[row]];
            int code = [ControlJoystick keycodeForProperties:self.targetButton.properties key:keys[row] fallback:fallback];
            return [self keyCellWithTitle:titles[row] code:code tableView:tableView];
        }
    }
    return [self inlineCellInTableView:tableView];
}

#pragma mark - Table delegate

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)indexPath {
    CCMenuSection section = [self sectionIdForIndex:indexPath.section];
    if (section == CCMenuSectionMapping || section == CCMenuSectionJoystickKeys || section == CCMenuSectionJoystickMenuKeys) {
        return YES;
    }
    if (section == CCMenuSectionJoystick) {
        CCJoystickRow rowId = [[self rowsForSectionId:section][indexPath.row] integerValue];
        if (rowId == CCJoystickRowSprintKey) {
            return YES;
        }
    }
    if (section == CCMenuSectionGeneral) {
        CCGeneralRow rowId = [[self rowsForSectionId:section][indexPath.row] integerValue];
        if (rowId == CCGeneralRowSize) {
            return YES;
        }
    }
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    return [cell.accessoryView isKindOfClass:UISwitch.class] || [cell.accessoryView isKindOfClass:UITextField.class];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self.view endEditing:YES];

    CCMenuSection section = [self sectionIdForIndex:indexPath.section];
    NSInteger row = indexPath.row;
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];

    if (section == CCMenuSectionMapping) {
        [HapticManager.shared play:HapticTypeSelection];
        [self presentKeyPickerForMappingSlot:row sourceView:cell];
        return;
    }
    if (section == CCMenuSectionJoystickKeys) {
        NSArray<NSString *> *keys = @[@"keyUp", @"keyDown", @"keyLeft", @"keyRight"];
        [HapticManager.shared play:HapticTypeSelection];
        [self presentKeyPickerForProperty:keys[row] sourceView:cell];
        return;
    }
    if (section == CCMenuSectionJoystickMenuKeys) {
        NSArray<NSString *> *keys = @[@"menuKeyUp", @"menuKeyDown", @"menuKeyLeft", @"menuKeyRight"];
        [HapticManager.shared play:HapticTypeSelection];
        [self presentKeyPickerForProperty:keys[row] sourceView:cell];
        return;
    }
    if (section == CCMenuSectionJoystick) {
        CCJoystickRow rowId = [[self rowsForSectionId:section][row] integerValue];
        if (rowId == CCJoystickRowSprintKey) {
            [HapticManager.shared play:HapticTypeSelection];
            [self presentKeyPickerForProperty:@"sprintKey" sourceView:cell];
            return;
        }
    }
    if (section == CCMenuSectionGeneral) {
        CCGeneralRow rowId = [[self rowsForSectionId:section][row] integerValue];
        if (rowId == CCGeneralRowSize) {
            UITextField *field = [self firstTextFieldInView:cell.contentView];
            [field becomeFirstResponder];
            return;
        }
    }
    if ([cell.accessoryView isKindOfClass:UISwitch.class]) {
        UISwitch *toggle = (UISwitch *)cell.accessoryView;
        [toggle setOn:!toggle.isOn animated:YES];
        [self switchChanged:toggle];
    } else if ([cell.accessoryView isKindOfClass:UITextField.class]) {
        [cell.accessoryView becomeFirstResponder];
    }
}

- (UITextField *)firstTextFieldInView:(UIView *)view {
    if ([view isKindOfClass:UITextField.class]) {
        return (UITextField *)view;
    }
    for (UIView *subview in view.subviews) {
        UITextField *field = [self firstTextFieldInView:subview];
        if (field) return field;
    }
    return nil;
}

#pragma mark - Actions

- (void)textFieldEditingChanged:(UITextField *)sender {
    switch (sender.tag) {
        case CCTextFieldTagName:
            self.targetButton.properties[@"name"] = sender.text ?: @"";
            [self updateSubtitle];
            break;
        case CCTextFieldTagWidth:
            self.targetButton.properties[@"width"] = @(sender.text.floatValue);
            [self updateStrokeWidthSliderMax];
            break;
        case CCTextFieldTagHeight:
            self.targetButton.properties[@"height"] = @(sender.text.floatValue);
            [self updateStrokeWidthSliderMax];
            break;
        default:
            return;
    }
    [self.targetButton update];
}

- (void)updateStrokeWidthSliderMax {
    CGFloat maxValue = MAX([self.targetButton.properties[@"width"] doubleValue], [self.targetButton.properties[@"height"] doubleValue]) / 2.0;
    maxValue = MAX(maxValue, 1.0);
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        if (![cell isKindOfClass:CCStackedCell.class]) continue;
        for (UIView *subview in cell.contentView.subviews) {
            if ([subview isKindOfClass:UISlider.class] && subview.tag == CCSliderTagStrokeWidth) {
                UISlider *slider = (UISlider *)subview;
                slider.maximumValue = maxValue;
                if (slider.value > maxValue) {
                    slider.value = maxValue;
                    self.targetButton.properties[@"strokeWidth"] = @((NSInteger)maxValue);
                }
            }
        }
    }
}

- (void)colorWellChanged:(UIColorWell *)sender {
    UIColor *color = sender.selectedColor ?: UIColor.clearColor;
    if (sender.tag == CCColorWellTagBackground) {
        self.targetButton.properties[@"bgColor"] = @(convertUIColor2ARGB(color));
    } else if (sender.tag == CCColorWellTagStroke) {
        self.targetButton.properties[@"strokeColor"] = @(convertUIColor2ARGB(color));
    }
    [self.targetButton update];
}

- (void)sliderChanged:(UISlider *)sender {
    CGFloat value = round(sender.value);
    sender.value = value;
    switch (sender.tag) {
        case CCSliderTagStrokeWidth:
            self.targetButton.properties[@"strokeWidth"] = @((NSInteger)value);
            break;
        case CCSliderTagCornerRadius:
            self.targetButton.properties[@"cornerRadius"] = @((NSInteger)value);
            break;
        case CCSliderTagOpacity:
            self.targetButton.properties[@"opacity"] = @(value / 100.0);
            break;
        case CCSliderTagDeadzone:
            self.targetButton.properties[@"deadzone"] = @(value / 100.0);
            break;
        case CCSliderTagSprintThreshold:
            self.targetButton.properties[@"sprintThreshold"] = @(value / 100.0);
            break;
        case CCSliderTagCameraSensitivity:
            self.targetButton.properties[@"cameraSensitivity"] = @((NSInteger)value);
            break;
        default:
            break;
    }
    [self updateValueLabelForSlider:sender];
    [self.targetButton update];
}

- (void)updateValueLabelForSlider:(UISlider *)slider {
    UIView *view = slider;
    while (view && ![view isKindOfClass:CCStackedCell.class]) {
        view = view.superview;
    }
    if (![view isKindOfClass:CCStackedCell.class]) return;
    CCStackedCell *cell = (CCStackedCell *)view;
    CGFloat value = round(slider.value);
    switch (slider.tag) {
        case CCSliderTagStrokeWidth:
        case CCSliderTagCameraSensitivity:
            cell.valueLabel.text = [NSString stringWithFormat:@"%d", (int)value];
            break;
        case CCSliderTagCornerRadius:
        case CCSliderTagOpacity:
        case CCSliderTagDeadzone:
        case CCSliderTagSprintThreshold:
            cell.valueLabel.text = [NSString stringWithFormat:@"%d%%", (int)value];
            break;
        default:
            break;
    }
}

- (void)switchChanged:(UISwitch *)sender {
    NSString *key = nil;
    switch (sender.tag) {
        case CCSwitchTagToggleable:
            key = @"isToggle";
            break;
        case CCSwitchTagMousePass:
            key = @"passThruEnabled";
            break;
        case CCSwitchTagSwipeable:
            key = @"isSwipeable";
            break;
        case CCSwitchTagForwardLock:
            key = @"forwardLock";
            break;
        case CCSwitchTagInvertY:
            key = @"invertY";
            break;
        case CCSwitchTagAutoSprintResume:
            key = @"autoSprintResume";
            break;
        default:
            break;
    }
    if (key) {
        self.targetButton.properties[key] = @(sender.isOn);
        [self.targetButton update];
    }
}

- (void)segmentChanged:(UISegmentedControl *)sender {
    switch (sender.tag) {
        case CCSegmentTagOrientation: {
            if (![self isDrawer]) return;
            NSInteger index = sender.selectedSegmentIndex;
            if (index < 0 || index >= (NSInteger)self.orientationValues.count) return;
            ControlDrawer *drawer = (ControlDrawer *)self.targetButton;
            drawer.drawerData[@"orientation"] = self.orientationValues[index];
            [drawer syncButtons];
            break;
        }
        case CCSegmentTagVisibility: {
            NSInteger index = sender.selectedSegmentIndex;
            if (index < 0) return;
            self.targetButton.properties[@"displayInGame"] = @(index != VISIBILITY_IN_MENU);
            self.targetButton.properties[@"displayInMenu"] = @(index != VISIBILITY_IN_GAME);
            [self.targetButton update];
            break;
        }
        case CCSegmentTagJoystickMode: {
            self.targetButton.properties[@"mode"] = sender.selectedSegmentIndex == 1 ? @"camera" : @"movement";
            [self.targetButton update];
            [self rebuildSections];
            [self.tableView reloadData];
            break;
        }
        case CCSegmentTagJoystickSprintTaps: {
            self.targetButton.properties[@"sprintTapCount"] = @(sender.selectedSegmentIndex == 1 ? 2 : 1);
            [self.targetButton update];
            break;
        }
        case CCSegmentTagJoystickMenuMode: {
            self.targetButton.properties[@"menuMode"] = sender.selectedSegmentIndex == 1 ? @"keys" : @"mouse";
            [self.targetButton update];
            [self rebuildSections];
            [self.tableView reloadData];
            break;
        }
        default:
            break;
    }
}

#pragma mark - Key picker

- (void)presentKeyPickerForMappingSlot:(NSInteger)slot sourceView:(UIView *)sourceView {
    self.activeMappingSlot = slot;
    self.activeJoystickKeyProperty = nil;
    int code = [[self targetKeycodes][slot] intValue];
    [self presentKeyPickerWithCode:code sourceView:sourceView joystick:NO];
}

- (void)presentKeyPickerForProperty:(NSString *)property sourceView:(UIView *)sourceView {
    self.activeMappingSlot = NSNotFound;
    self.activeJoystickKeyProperty = property;
    int fallback = [self joystickFallbackKeycodeForProperty:property];
    int code = [ControlJoystick keycodeForProperties:self.targetButton.properties key:property fallback:fallback];
    [self presentKeyPickerWithCode:code sourceView:sourceView joystick:YES];
}

- (void)presentKeyPickerWithCode:(int)code sourceView:(UIView *)sourceView joystick:(BOOL)joystick {
    CCKeyPickerViewController *picker = [[CCKeyPickerViewController alloc] init];
    picker.delegate = self;
    picker.keyTitles = joystick ? self.joystickKeyTitles : self.keyCodeMap;
    picker.keyCodes = joystick ? self.joystickKeyCodes : self.keyValueMap;
    picker.selectedCode = code;
    picker.modalPresentationStyle = UIModalPresentationPopover;
    picker.preferredContentSize = CGSizeMake(340.0, 340.0);

    UIPopoverPresentationController *popover = picker.popoverPresentationController;
    popover.sourceView = sourceView ?: self.view;
    popover.sourceRect = sourceView ? sourceView.bounds : CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1.0, 1.0);
    popover.permittedArrowDirections = UIPopoverArrowDirectionAny;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)keyPicker:(CCKeyPickerViewController *)picker didPickCode:(int)code {
    if (self.activeJoystickKeyProperty.length > 0) {
        self.targetButton.properties[self.activeJoystickKeyProperty] = @(code);
        [self.targetButton update];
    } else if (self.activeMappingSlot != NSNotFound) {
        NSMutableArray *keycodes = [self targetKeycodes];
        if (self.activeMappingSlot < (NSInteger)keycodes.count) {
            keycodes[self.activeMappingSlot] = @(code);
        }
    }
    self.activeJoystickKeyProperty = nil;
    self.activeMappingSlot = NSNotFound;
    [self.tableView reloadData];
}

#pragma mark - Finish / cancel

- (void)actionEditCancel {
    [self.view endEditing:YES];
    [HapticManager.shared play:HapticTypeLight];
    NSMutableDictionary *properties = self.targetButton.properties;
    if (self.oldProperties && properties) {
        [properties removeAllObjects];
        [properties addEntriesFromDictionary:self.oldProperties];
    }
    if ([self isDrawer] && self.oldOrientation != nil) {
        ControlDrawer *drawer = (ControlDrawer *)self.targetButton;
        drawer.drawerData[@"orientation"] = self.oldOrientation;
        [drawer syncButtons];
    }
    [self.targetButton update];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)actionEditFinish {
    [self.view endEditing:YES];
    [HapticManager.shared play:HapticTypeLight];

    NSMutableDictionary *newProperties = self.targetButton.properties.mutableCopy;
    NSArray *newKeycodes = newProperties[@"keycodes"];
    if ([newKeycodes isKindOfClass:NSArray.class]) {
        newProperties[@"keycodes"] = [newKeycodes copy];
    }
    if (self.oldProperties) {
        for (NSString *key in self.oldProperties) {
            if ([self.oldProperties[key] isEqual:newProperties[key]]) {
                [newProperties removeObjectForKey:key];
            }
        }
    }

    if ([self.presentingViewController respondsToSelector:@selector(doUpdateButton:from:to:)]) {
        [(CustomControlsViewController *)self.presentingViewController
            doUpdateButton:self.targetButton from:self.oldProperties to:newProperties];
    }
    self.oldProperties = nil;
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Text field delegate

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    self.activeTextField = textField;
    [self scrollActiveFieldVisible];
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    self.activeTextField = nil;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)scrollActiveFieldVisible {
    UITextField *field = self.activeTextField;
    if (field == nil) return;
    UIView *view = field;
    while (view && ![view isKindOfClass:UITableViewCell.class]) {
        view = view.superview;
    }
    if (![view isKindOfClass:UITableViewCell.class]) return;
    NSIndexPath *indexPath = [self.tableView indexPathForCell:(UITableViewCell *)view];
    if (indexPath) {
        [self.tableView scrollToRowAtIndexPath:indexPath atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
    }
}

#pragma mark - Keyboard

- (void)keyboardWillChangeFrame:(NSNotification *)notification {
    CGRect keyboardFrame = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect keyboardFrameInView = [self.view convertRect:keyboardFrame fromView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(self.cardView.frame) - CGRectGetMinY(keyboardFrameInView));
    NSTimeInterval duration = [notification.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = [notification.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];

    [UIView animateWithDuration:duration delay:0 options:(UIViewAnimationOptions)(curve << 16) animations:^{
        self.tableView.contentInset = UIEdgeInsetsMake(0, 0, overlap + 12.0, 0);
        self.tableView.scrollIndicatorInsets = UIEdgeInsetsMake(0, 0, overlap, 0);
    } completion:^(BOOL finished) {
        [self scrollActiveFieldVisible];
    }];
}

- (void)keyboardWillHide:(NSNotification *)notification {
    NSTimeInterval duration = [notification.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = [notification.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [UIView animateWithDuration:duration delay:0 options:(UIViewAnimationOptions)(curve << 16) animations:^{
        self.tableView.contentInset = UIEdgeInsetsZero;
        self.tableView.scrollIndicatorInsets = UIEdgeInsetsZero;
    } completion:nil];
}

@end
