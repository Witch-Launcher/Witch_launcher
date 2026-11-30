#import "CustomControlsViewController.h"
#import "DBNumberedSlider.h"
#import "FileListViewController.h"
#import "LauncherPreferences.h"
#import "ios_uikit_bridge.h"
#import "AppSheet.h"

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

#define TAG_SLIDER_STROKEWIDTH 10
#define TAG_SLIDER_DEADZONE 11
#define TAG_SLIDER_SPRINT_THRESHOLD 12
#define TAG_SLIDER_CAMERA_SENSITIVITY 13

#define VISIBILITY_ALWAYS 0
#define VISIBILITY_IN_GAME 1
#define VISIBILITY_IN_MENU 2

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
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    _picker = [[UIPickerView alloc] init];
    _picker.dataSource = self;
    _picker.delegate = self;
    _picker.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_picker];

    UIToolbar *toolbar = [[UIToolbar alloc] init];
    toolbar.translatesAutoresizingMaskIntoConstraints = NO;
    UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(actionCancel)];
    UIBarButtonItem *flexible = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(actionDone)];
    toolbar.items = @[cancel, flexible, done];
    [self.view addSubview:toolbar];

    [NSLayoutConstraint activateConstraints:@[
        [_picker.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_picker.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_picker.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [toolbar.topAnchor constraintEqualToAnchor:_picker.bottomAnchor],
        [toolbar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [toolbar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [toolbar.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [toolbar.heightAnchor constraintEqualToConstant:44.0],
    ]];

    if (self.keyCodes.count > 0) {
        NSUInteger row = [self.keyCodes indexOfObject:@(self.selectedCode)];
        if (row != NSNotFound) {
            [_picker selectRow:row inComponent:0 animated:NO];
        }
    }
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

@end

#pragma mark - CCMenuViewController

CGFloat currentY;

@interface CCMenuViewController () <UIPickerViewDataSource, UIPickerViewDelegate, CCKeyPickerDelegate> {
}

@property(nonatomic) NSMutableArray *keyCodeMap, *keyValueMap;
@property(nonatomic) NSArray *arrOrientation, *arrVisibility;
@property(nonatomic) NSMutableDictionary* oldProperties;

@property UITextField *activeField;
@property(nonatomic) UIScrollView* scrollView;
@property(nonatomic) UITextField *editName, *editSizeWidth, *editSizeHeight;
@property(nonatomic) UITextView* editMapping;
@property(nonatomic) UIPickerView* pickerMapping;
@property(nonatomic) UISegmentedControl *ctrlOrientation, *ctrlVisibility;
@property(nonatomic) UISwitch *switchFwdLock, *switchToggleable, *switchMousePass, *switchSwipeable;
@property(nonatomic) UIColorWell *colorWellBackground, *colorWellStroke;
@property(nonatomic) DBNumberedSlider *sliderStrokeWidth, *sliderCornerRadius, *sliderOpacity;

@property(nonatomic) UISegmentedControl *ctrlJoystickMode;
@property(nonatomic) UIStackView *joystickSectionStack, *joystickMovementStack, *joystickCameraStack;
@property(nonatomic) CGFloat joystickSectionTop, joystickSectionWidth;
@property(nonatomic) NSArray<NSString *> *joystickKeyTitles;
@property(nonatomic) NSArray<NSNumber *> *joystickKeyCodes;
@property(nonatomic) NSMutableArray<UIButton *> *joystickKeyButtons;
@property(nonatomic) NSString *activeJoystickKeyProperty;
@property(nonatomic) DBNumberedSlider *sliderDeadzone, *sliderSprintThreshold, *sliderCameraSensitivity;
@property(nonatomic) UISwitch *switchInvertY;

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
    NSMutableArray *keycodes = self.targetButton.properties[@"keycodes"];
    if (![keycodes isKindOfClass:NSMutableArray.class]) {
        keycodes = [[keycodes isKindOfClass:NSArray.class] ? keycodes : @[] mutableCopy];
        self.targetButton.properties[@"keycodes"] = keycodes;
    }
    while (keycodes.count < 4) {
        [keycodes addObject:@0];
    }
    return keycodes;
}

- (UILabel*)addLabel:(NSString *)name {
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0.0, currentY, 0.0, 0.0)];
    label.text = name;
    label.numberOfLines = 0;
    [label sizeToFit];
    [self.scrollView addSubview:label];
    return label;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.keyCodeMap = [[NSMutableArray alloc] init];
    self.keyValueMap = [[NSMutableArray alloc] init];
    initKeycodeTable(self.keyCodeMap, self.keyValueMap);

    self.oldProperties = [self snapshotOfProperties:self.targetButton.properties];
    currentY = 6.0;

    CGFloat shortest = MIN(self.view.frame.size.width, self.view.frame.size.height);
    CGFloat tempW = MIN(self.view.frame.size.width * 0.75, shortest);
    CGFloat tempH = MIN(self.view.frame.size.height * 0.6, shortest);

    UIBlurEffectStyle blurStyle = UIBlurEffectStyleSystemMaterial;
    UIVisualEffectView *blurView;
    blurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:blurStyle]];
    blurView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
    blurView.frame = CGRectMake(
        (self.view.frame.size.width - MAX(tempW, tempH))/2,
        (self.view.frame.size.height - MIN(tempW, tempH))/2,
        MAX(tempW, tempH), MIN(tempW, tempH));
    blurView.layer.cornerRadius = 10.0;
    blurView.clipsToBounds = YES;
    [self.view addSubview:blurView];

    UIBarButtonItem *btnFlexibleSpace = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:self action:nil];

    UIToolbar *popoverToolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0.0, 0.0,   blurView.frame.size.width, 44.0)];
    UIPanGestureRecognizer *dragVCGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragViewController:)];
    dragVCGesture.minimumNumberOfTouches = 1;
    dragVCGesture.maximumNumberOfTouches = 1;
    [popoverToolbar addGestureRecognizer:dragVCGesture];
    
    UIBarButtonItem *popoverCancelButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(actionEditCancel)];
    UIBarButtonItem *popoverDoneButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(actionEditFinish)];
    popoverToolbar.items = @[popoverCancelButton, btnFlexibleSpace, popoverDoneButton]; 
    [blurView.contentView addSubview:popoverToolbar];

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(5.0, popoverToolbar.frame.size.height, blurView.frame.size.width - 10.0, blurView.frame.size.height - popoverToolbar.frame.size.height)];
    self.scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [blurView.contentView addSubview:self.scrollView];

    UIToolbar *editPickToolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0.0, 0.0, blurView.frame.size.width, 44.0)];
 
    UIBarButtonItem *editDoneButton = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closeTextField)];
    editPickToolbar.items = @[btnFlexibleSpace, editDoneButton];

    CGFloat width = blurView.frame.size.width - 10.0;
    CGFloat height = blurView.frame.size.height - 10.0;


    // Property: Name
    if (![self.targetButton isKindOfClass:ControlJoystick.class]) {
        UILabel *labelName = [self addLabel:localize(@"custom_controls.button_edit.name", nil)];
        self.editName = [[UITextField alloc] initWithFrame:CGRectMake(labelName.frame.size.width + 5.0, currentY, width - labelName.frame.size.width - 5.0, labelName.frame.size.height)];
        [self.editName addTarget:self action:@selector(textFieldEditingChanged) forControlEvents:UIControlEventEditingChanged];
        [self.editName addTarget:self.editName action:@selector(resignFirstResponder) forControlEvents:UIControlEventEditingDidEndOnExit];
        self.editName.placeholder = localize(@"custom_controls.button_edit.name", nil);
        self.editName.returnKeyType = UIReturnKeyDone;
        self.editName.text = self.targetButton.properties[@"name"];
        [self.scrollView addSubview:self.editName];
        currentY += labelName.frame.size.height + 15.0;
    }

    if (![self.targetButton isKindOfClass:ControlSubButton.class] ||
    [((ControlSubButton *)self.targetButton).parentDrawer.drawerData[@"orientation"] isEqualToString:@"FREE"]) {
        // Property: Size
        UILabel *labelSize = [self addLabel:localize(@"custom_controls.button_edit.size", nil)];
        // width / 2.0 + (labelSize.frame.size.width + 4.0) / 2.0
        CGFloat editSizeWidthValue = (width - labelSize.frame.size.width) / 2 - labelSize.frame.size.height / 2;
        UILabel *labelSizeX = [[UILabel alloc] initWithFrame:CGRectMake(labelSize.frame.size.width + editSizeWidthValue, labelSize.frame.origin.y, labelSize.frame.size.height, labelSize.frame.size.height)];
        labelSizeX.text = @"x";
        [self.scrollView addSubview:labelSizeX];
        self.editSizeWidth = [[UITextField alloc] initWithFrame:CGRectMake(labelSize.frame.size.width, labelSize.frame.origin.y, editSizeWidthValue, labelSize.frame.size.height)];
        [self.editSizeWidth addTarget:self action:@selector(textFieldEditingChanged) forControlEvents:UIControlEventEditingChanged];
        [self.editSizeWidth addTarget:self.editSizeWidth action:@selector(resignFirstResponder) forControlEvents:UIControlEventEditingDidEndOnExit];
        self.editSizeWidth.keyboardType = UIKeyboardTypeDecimalPad;
        self.editSizeWidth.placeholder = @"width";
        self.editSizeWidth.returnKeyType = UIReturnKeyDone;
        self.editSizeWidth.text = [self.targetButton.properties[@"width"] stringValue];
        self.editSizeWidth.textAlignment = NSTextAlignmentCenter;
        [self.scrollView addSubview:self.editSizeWidth];
        self.editSizeHeight = [[UITextField alloc] initWithFrame:CGRectMake(labelSizeX.frame.origin.x + labelSizeX.frame.size.width, labelSize.frame.origin.y, editSizeWidthValue, labelSize.frame.size.height)];
        [self.editSizeHeight addTarget:self action:@selector(textFieldEditingChanged) forControlEvents:UIControlEventEditingChanged];
        [self.editSizeHeight addTarget:self.editSizeHeight action:@selector(resignFirstResponder) forControlEvents:UIControlEventEditingDidEndOnExit];
        self.editSizeHeight.keyboardType = UIKeyboardTypeDecimalPad;
        self.editSizeHeight.placeholder = @"height";
        self.editSizeHeight.returnKeyType = UIReturnKeyDone;
        self.editSizeHeight.text = [self.targetButton.properties[@"height"] stringValue];
        self.editSizeHeight.textAlignment = NSTextAlignmentCenter;
        [self.scrollView addSubview:self.editSizeHeight];
        currentY += labelSize.frame.size.height + 15.0;
    }


    if ([self.targetButton isKindOfClass:ControlDrawer.class]) {
        // Property: Orientation
        self.arrOrientation = @[@"DOWN", @"LEFT", @"UP", @"RIGHT", @"FREE"];
        UILabel *labelOrientation = [self addLabel:localize(@"custom_controls.button_edit.orientation", nil)];
        self.ctrlOrientation = [[UISegmentedControl alloc] initWithItems:self.arrOrientation];
        [self.ctrlOrientation addTarget:self action:@selector(orientationValueChanged:) forControlEvents:UIControlEventValueChanged];
        self.ctrlOrientation.frame = CGRectMake(labelOrientation.frame.size.width + 5.0, currentY - 5.0, width - labelOrientation.frame.size.width - 5.0, 30.0);
        self.ctrlOrientation.selectedSegmentIndex = [self.arrOrientation indexOfObject:
            ((ControlDrawer *)self.targetButton).drawerData[@"orientation"]];
        [self.scrollView addSubview:self.ctrlOrientation];
        currentY += labelOrientation.frame.size.height + 15.0;
    } else if (![self.targetButton isKindOfClass:ControlJoystick.class]) {
        // Property: Mapping
        UILabel *labelMapping = [self addLabel:localize(@"custom_controls.button_edit.mapping", nil)];

        self.editMapping = [[UITextView alloc] initWithFrame:CGRectMake(0,0,1,1)];
        self.editMapping.text = @"\n\n\n";
        [self.editMapping sizeToFit];
        self.editMapping.scrollEnabled = NO;
        self.editMapping.frame = CGRectMake(labelMapping.frame.size.width + 5.0, labelMapping.frame.origin.y, width - labelMapping.frame.size.width - 5.0, self.editMapping.frame.size.height);

        self.pickerMapping = [[UIPickerView alloc] init];
        self.pickerMapping.delegate = self;
        self.pickerMapping.dataSource = self;
        [self.pickerMapping reloadAllComponents];
        NSArray *keycodes = [self targetKeycodes];
        for (int i = 0; i < 4; i++) {
            NSUInteger row = [self.keyValueMap indexOfObject:keycodes[i]];
            if (row != NSNotFound) {
                [self.pickerMapping selectRow:row inComponent:i animated:NO];
            }
        }
        [self pickerView:self.pickerMapping didSelectRow:0 inComponent:0];

        self.editMapping.inputAccessoryView = editPickToolbar;
        self.editMapping.inputView = self.pickerMapping;
        [self.scrollView addSubview:self.editMapping];
        currentY += self.editMapping.frame.size.height + 15.0;
    }


    if (![self.targetButton isKindOfClass:ControlJoystick.class]) {
        // Property: Toggleable
        UILabel *labelToggleable = [self addLabel:localize(@"custom_controls.button_edit.toggleable", nil)];
        self.switchToggleable = [[UISwitch alloc] initWithFrame:CGRectMake(width - 62.0, currentY - 5.0, 50.0, 30)];
        [self.switchToggleable setOn:[self.targetButton.properties[@"isToggle"] boolValue] animated:NO];
        [self.scrollView addSubview:self.switchToggleable];
        currentY += labelToggleable.frame.size.height + 15.0;


        // Property: Mouse pass
        UILabel *labelMousePass = [self addLabel:localize(@"custom_controls.button_edit.mouse_pass", nil)];
        self.switchMousePass = [[UISwitch alloc] initWithFrame:CGRectMake(width - 62.0, currentY - 5.0, 50.0, 30)];
        [self.switchMousePass setOn:[self.targetButton.properties[@"passThruEnabled"] boolValue]];
        [self.scrollView addSubview:self.switchMousePass];
        currentY += labelMousePass.frame.size.height + 15.0;


        // Property: Swipeable
        UILabel *labelSwipeable = [self addLabel:localize(@"custom_controls.button_edit.swipeable", nil)];
        self.switchSwipeable = [[UISwitch alloc] initWithFrame:CGRectMake(width - 62.0, currentY - 5.0, 50.0, 30)];
        [self.switchSwipeable setOn:[self.targetButton.properties[@"isSwipeable"] boolValue]];
        [self.scrollView addSubview:self.switchSwipeable];
        currentY += labelSwipeable.frame.size.height + 15.0;
    }


    // Property: Background color
    UILabel *labelBGColor = [self addLabel:localize(@"custom_controls.button_edit.bg_color", nil)];
    self.colorWellBackground = [[UIColorWell alloc] initWithFrame:CGRectMake(width - 42.0, currentY - 5.0, 30.0, 30.0)];
    [self.colorWellBackground addTarget:self action:@selector(colorWellChanged) forControlEvents:UIControlEventValueChanged];
    self.colorWellBackground.selectedColor = convertARGB2UIColor([self.targetButton.properties[@"bgColor"] intValue]);
    [self.scrollView addSubview:self.colorWellBackground];
    currentY += labelBGColor.frame.size.height + 15.0;

    // Property: Stroke width
    UILabel *labelStrokeWidth = [self addLabel:localize(@"custom_controls.button_edit.stroke_width", nil)];
    self.sliderStrokeWidth = [[DBNumberedSlider alloc] initWithFrame:CGRectMake(labelStrokeWidth.frame.size.width + 5.0, currentY - 5.0, width - labelStrokeWidth.frame.size.width - 5.0, 30.0)];
    self.sliderStrokeWidth.continuous = YES;
    self.sliderStrokeWidth.maximumValue = MAX([self.targetButton.properties[@"width"] intValue], [self.targetButton.properties[@"height"] intValue]) / 2;
    self.sliderStrokeWidth.tag = TAG_SLIDER_STROKEWIDTH;
    self.sliderStrokeWidth.value = [self.targetButton.properties[@"strokeWidth"] intValue];
    [self.sliderStrokeWidth addTarget:self action:@selector(sliderValueChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:self.sliderStrokeWidth];
    currentY += labelStrokeWidth.frame.size.height + 15.0;


    // Property: Stroke color
    UILabel *labelStrokeColor = [self addLabel:localize(@"custom_controls.button_edit.stroke_color", nil)];
    self.colorWellStroke = [[UIColorWell alloc] initWithFrame:CGRectMake(width - 42.0, currentY - 5.0, 30.0, 30.0)];
    [self.colorWellStroke addTarget:self action:@selector(colorWellChanged) forControlEvents:UIControlEventValueChanged];
    self.colorWellStroke.selectedColor = convertARGB2UIColor([self.targetButton.properties[@"strokeColor"] intValue]);
    [self.scrollView addSubview:self.colorWellStroke];
    currentY += labelStrokeColor.frame.size.height + 15.0;


    // Property: Corner radius
    if (![self.targetButton isKindOfClass:ControlJoystick.class]) {
        UILabel *labelCornerRadius = [self addLabel:localize(@"custom_controls.button_edit.corner_radius", nil)];
        self.sliderCornerRadius = [[DBNumberedSlider alloc] initWithFrame:CGRectMake(labelCornerRadius.frame.size.width + 5.0, currentY - 5.0, width - labelCornerRadius.frame.size.width - 5.0, 30.0)];
        self.sliderCornerRadius.continuous = YES;
        self.sliderCornerRadius.maximumValue = 100;
        self.sliderCornerRadius.value = [self.targetButton.properties[@"cornerRadius"] intValue];
        [self.sliderCornerRadius addTarget:self action:@selector(sliderValueChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:self.sliderCornerRadius];
        currentY += labelCornerRadius.frame.size.height + 15.0;
    }


    // Property: Button Opacity
    UILabel *labelOpacity = [self addLabel:localize(@"custom_controls.button_edit.opacity", nil)];
    self.sliderOpacity = [[DBNumberedSlider alloc] initWithFrame:CGRectMake(labelOpacity.frame.size.width + 5.0, currentY - 5.0, width - labelOpacity.frame.size.width - 5.0, 30.0)];
    self.sliderOpacity.continuous = YES;
    self.sliderOpacity.minimumValue = 1;
    self.sliderOpacity.maximumValue = 100;
    self.sliderOpacity.value = [self.targetButton.properties[@"opacity"] floatValue] * 100.0;
    [self.sliderOpacity addTarget:self action:@selector(sliderValueChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrollView addSubview:self.sliderOpacity];
    currentY += labelOpacity.frame.size.height + 15.0;


    // Property: Visibility
    self.arrVisibility = @[localize(@"Always", nil), localize(@"In game", nil), localize(@"In menu", nil)];
    UILabel *labelVisibility = [self addLabel:localize(@"custom_controls.button_edit.visibility", nil)];
    self.ctrlVisibility = [[UISegmentedControl alloc] initWithItems:self.arrVisibility];
    [self.ctrlVisibility addTarget:self action:@selector(visibilityValueChanged:) forControlEvents:UIControlEventValueChanged];
    self.ctrlVisibility.frame = CGRectMake(labelVisibility.frame.size.width + 5.0, currentY - 5.0, width - labelVisibility.frame.size.width - 5.0, 30.0);
    BOOL displayInGame = [self.targetButton.properties[@"displayInGame"] boolValue];
    BOOL displayInMenu = [self.targetButton.properties[@"displayInMenu"] boolValue];
    if (displayInGame && displayInMenu) {
        self.ctrlVisibility.selectedSegmentIndex = VISIBILITY_ALWAYS;
    } else if (displayInGame) {
        self.ctrlVisibility.selectedSegmentIndex = VISIBILITY_IN_GAME;
    } else if (displayInMenu) {
        self.ctrlVisibility.selectedSegmentIndex = VISIBILITY_IN_MENU;
    } // else the segment is not chosen
    [self.scrollView addSubview:self.ctrlVisibility];
    currentY += labelVisibility.frame.size.height + 15.0;

    if ([self.targetButton isKindOfClass:ControlJoystick.class]) {
        [self buildJoystickSettingsWithWidth:width];
    }

    self.scrollView.contentSize = CGSizeMake(self.scrollView.contentSize.width, currentY);
}

#pragma mark - Joystick settings

- (UIStackView *)joystickRowWithTitle:(NSString *)title control:(UIView *)control {
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.numberOfLines = 0;
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    BOOL stretchy = [control isKindOfClass:UISlider.class] || [control isKindOfClass:UIButton.class];
    [label setContentHuggingPriority:stretchy ? UILayoutPriorityDefaultHigh : UILayoutPriorityDefaultLow
                             forAxis:UILayoutConstraintAxisHorizontal];
    [control setContentHuggingPriority:stretchy ? UILayoutPriorityDefaultLow : UILayoutPriorityDefaultHigh
                               forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, control]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8.0;
    return row;
}

- (UILabel *)joystickHeaderLabel:(NSString *)title {
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.textColor = UIColor.secondaryLabelColor;
    return label;
}

- (DBNumberedSlider *)joystickSliderWithMax:(CGFloat)maxValue value:(CGFloat)value tag:(NSInteger)tag {
    DBNumberedSlider *slider = [[DBNumberedSlider alloc] initWithFrame:CGRectZero];
    slider.continuous = YES;
    slider.minimumValue = 0;
    slider.maximumValue = maxValue;
    slider.value = value;
    slider.tag = tag;
    [slider addTarget:self action:@selector(sliderValueChanged:) forControlEvents:UIControlEventValueChanged];
    [slider setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    return slider;
}

- (int)joystickFallbackKeycodeForProperty:(NSString *)property {
    if ([property isEqualToString:@"keyUp"]) return GLFW_KEY_W;
    if ([property isEqualToString:@"keyDown"]) return GLFW_KEY_S;
    if ([property isEqualToString:@"keyLeft"]) return GLFW_KEY_A;
    if ([property isEqualToString:@"keyRight"]) return GLFW_KEY_D;
    if ([property isEqualToString:@"sprintKey"]) return GLFW_KEY_LEFT_CONTROL;
    return 0;
}

- (UIButton *)joystickKeyButtonWithProperty:(NSString *)property {
    int fallback = [self joystickFallbackKeycodeForProperty:property];
    int code = [ControlJoystick keycodeForProperties:self.targetButton.properties key:property fallback:fallback];

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:[ControlJoystick displayNameForKeycode:code] forState:UIControlStateNormal];
    button.accessibilityIdentifier = property;
    button.backgroundColor = UIColor.tertiarySystemFillColor;
    button.layer.cornerRadius = 6.0;
    button.contentEdgeInsets = UIEdgeInsetsMake(4.0, 12.0, 4.0, 12.0);
    [button addTarget:self action:@selector(joystickKeyButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
    [button setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [self.joystickKeyButtons addObject:button];
    return button;
}

- (void)buildJoystickSettingsWithWidth:(CGFloat)width {
    self.joystickSectionTop = currentY;
    self.joystickSectionWidth = width;
    self.joystickKeyButtons = [NSMutableArray array];

    NSMutableArray<NSString *> *keyTitles = [NSMutableArray array];
    NSMutableArray<NSNumber *> *keyCodes = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.keyCodeMap.count && i < self.keyValueMap.count; i++) {
        NSNumber *code = self.keyValueMap[i];
        if (code.intValue < 0) continue;
        [keyTitles addObject:self.keyCodeMap[i]];
        [keyCodes addObject:code];
    }
    self.joystickKeyTitles = keyTitles;
    self.joystickKeyCodes = keyCodes;

    self.ctrlJoystickMode = [[UISegmentedControl alloc] initWithItems:@[
        localize(@"custom_controls.button_edit.joystick_mode.movement", nil),
        localize(@"custom_controls.button_edit.joystick_mode.camera", nil)]];
    self.ctrlJoystickMode.selectedSegmentIndex = [ControlJoystick isCameraMode:self.targetButton.properties] ? 1 : 0;
    [self.ctrlJoystickMode addTarget:self action:@selector(joystickModeChanged:) forControlEvents:UIControlEventValueChanged];

    NSMutableDictionary *properties = self.targetButton.properties;

    NSMutableArray<UIView *> *movementRows = [NSMutableArray array];
    self.sliderDeadzone = [self joystickSliderWithMax:95.0
        value:[ControlJoystick floatForProperties:properties key:@"deadzone" fallback:0.35] * 100.0
        tag:TAG_SLIDER_DEADZONE];
    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_deadzone", nil) control:self.sliderDeadzone]];

    self.sliderSprintThreshold = [self joystickSliderWithMax:100.0
        value:[ControlJoystick floatForProperties:properties key:@"sprintThreshold" fallback:0.8] * 100.0
        tag:TAG_SLIDER_SPRINT_THRESHOLD];
    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_sprint_threshold", nil) control:self.sliderSprintThreshold]];

    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_sprint_key", nil)
        control:[self joystickKeyButtonWithProperty:@"sprintKey"]]];

    [movementRows addObject:[self joystickHeaderLabel:localize(@"custom_controls.button_edit.joystick_direction_keys", nil)]];
    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_key_up", nil)
        control:[self joystickKeyButtonWithProperty:@"keyUp"]]];
    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_key_down", nil)
        control:[self joystickKeyButtonWithProperty:@"keyDown"]]];
    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_key_left", nil)
        control:[self joystickKeyButtonWithProperty:@"keyLeft"]]];
    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_key_right", nil)
        control:[self joystickKeyButtonWithProperty:@"keyRight"]]];

    self.switchFwdLock = [[UISwitch alloc] init];
    [self.switchFwdLock setOn:[properties[@"forwardLock"] boolValue] animated:NO];
    [movementRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.forward_lock", nil) control:self.switchFwdLock]];

    self.joystickMovementStack = [[UIStackView alloc] initWithArrangedSubviews:movementRows];
    self.joystickMovementStack.axis = UILayoutConstraintAxisVertical;
    self.joystickMovementStack.spacing = 10.0;

    NSMutableArray<UIView *> *cameraRows = [NSMutableArray array];
    self.sliderCameraSensitivity = [self joystickSliderWithMax:300.0
        value:[ControlJoystick floatForProperties:properties key:@"cameraSensitivity" fallback:100.0]
        tag:TAG_SLIDER_CAMERA_SENSITIVITY];
    self.sliderCameraSensitivity.minimumValue = 1.0;
    [cameraRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_camera_sensitivity", nil) control:self.sliderCameraSensitivity]];

    self.switchInvertY = [[UISwitch alloc] init];
    [self.switchInvertY setOn:[ControlJoystick boolForProperties:properties key:@"invertY" fallback:NO] animated:NO];
    [cameraRows addObject:[self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_invert_y", nil) control:self.switchInvertY]];

    self.joystickCameraStack = [[UIStackView alloc] initWithArrangedSubviews:cameraRows];
    self.joystickCameraStack.axis = UILayoutConstraintAxisVertical;
    self.joystickCameraStack.spacing = 10.0;

    self.joystickSectionStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self joystickRowWithTitle:localize(@"custom_controls.button_edit.joystick_mode", nil) control:self.ctrlJoystickMode],
        self.joystickMovementStack,
        self.joystickCameraStack,
    ]];
    self.joystickSectionStack.axis = UILayoutConstraintAxisVertical;
    self.joystickSectionStack.spacing = 10.0;

    [self.scrollView addSubview:self.joystickSectionStack];
    [self updateJoystickSectionLayout];
    currentY = CGRectGetMaxY(self.joystickSectionStack.frame) + 10.0;
}

- (void)updateJoystickSectionLayout {
    BOOL cameraMode = [ControlJoystick isCameraMode:self.targetButton.properties];
    self.joystickMovementStack.hidden = cameraMode;
    self.joystickCameraStack.hidden = !cameraMode;

    CGSize fittingSize = [self.joystickSectionStack systemLayoutSizeFittingSize:CGSizeMake(self.joystickSectionWidth, 0)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    self.joystickSectionStack.frame = CGRectMake(0, self.joystickSectionTop, self.joystickSectionWidth, fittingSize.height);
    self.scrollView.contentSize = CGSizeMake(self.scrollView.contentSize.width, self.joystickSectionTop + fittingSize.height + 10.0);
}

- (void)joystickModeChanged:(UISegmentedControl *)sender {
    self.targetButton.properties[@"mode"] = sender.selectedSegmentIndex == 1 ? @"camera" : @"movement";
    [self updateJoystickSectionLayout];
}

- (void)joystickKeyButtonTapped:(UIButton *)sender {
    self.activeJoystickKeyProperty = sender.accessibilityIdentifier;
    int fallback = [self joystickFallbackKeycodeForProperty:self.activeJoystickKeyProperty];
    int code = [ControlJoystick keycodeForProperties:self.targetButton.properties key:self.activeJoystickKeyProperty fallback:fallback];

    CCKeyPickerViewController *picker = [[CCKeyPickerViewController alloc] init];
    picker.delegate = self;
    picker.keyTitles = self.joystickKeyTitles;
    picker.keyCodes = self.joystickKeyCodes;
    picker.selectedCode = code;
    picker.modalPresentationStyle = UIModalPresentationPopover;
    picker.preferredContentSize = CGSizeMake(320.0, 300.0);

    UIPopoverPresentationController *popover = picker.popoverPresentationController;
    popover.sourceView = sender;
    popover.sourceRect = sender.bounds;
    popover.permittedArrowDirections = UIPopoverArrowDirectionAny;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)keyPicker:(CCKeyPickerViewController *)picker didPickCode:(int)code {
    if (self.activeJoystickKeyProperty.length == 0) return;
    self.targetButton.properties[self.activeJoystickKeyProperty] = @(code);

    for (UIButton *button in self.joystickKeyButtons) {
        if ([button.accessibilityIdentifier isEqualToString:self.activeJoystickKeyProperty]) {
            [button setTitle:[ControlJoystick displayNameForKeycode:code] forState:UIControlStateNormal];
        }
    }
    [self.targetButton update];
}

#pragma mark - Gesture callback
- (void)dragViewController:(UIPanGestureRecognizer *)sender {
    static CGPoint lastPoint;
    CGPoint point = [sender translationInView:self.view];
    if (sender.state != UIGestureRecognizerStateBegan) {
        CGRect rect = self.view.subviews[0].frame;
        rect.origin.x = clamp(rect.origin.x - lastPoint.x + point.x, -self.view.frame.size.width/2, self.view.frame.size.width - sender.view.frame.size.width/2);
        rect.origin.y = clamp(rect.origin.y - lastPoint.y + point.y, 0, self.view.frame.size.height - sender.view.frame.size.height);
        self.view.subviews[0].frame = rect;
    }
    lastPoint = point;
}

#pragma mark - Color picker functions

- (void)colorWellChanged {
    self.targetButton.properties[@"bgColor"] = @(convertUIColor2ARGB(self.colorWellBackground.selectedColor));
    self.targetButton.properties[@"strokeColor"] = @(convertUIColor2ARGB(self.colorWellStroke.selectedColor));
    [self.targetButton update];
}

 - (void)textFieldEditingChanged {
    self.targetButton.properties[@"name"] = self.editName.text;
    self.targetButton.properties[@"width"]  = @([self.editSizeWidth.text floatValue]);
    self.targetButton.properties[@"height"] = @([self.editSizeHeight.text floatValue]);
    [self.targetButton update];
}

#pragma mark - Control editor
- (void)actionEditCancel {
    // The properties dictionary is the one stored in the layout, so its
    // content is restored in place instead of replacing the dictionary.
    NSMutableDictionary *properties = self.targetButton.properties;
    if (self.oldProperties && properties) {
        [properties removeAllObjects];
        for (NSString *key in self.oldProperties) {
            properties[key] = self.oldProperties[key];
        }
    }
    [self.targetButton update];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)actionEditFinish {
    if (self.switchFwdLock) {
        self.targetButton.properties[@"forwardLock"] = @(self.switchFwdLock.isOn);
    }
    if (self.switchInvertY) {
        self.targetButton.properties[@"invertY"] = @(self.switchInvertY.isOn);
    }
    self.targetButton.properties[@"isToggle"] = @(self.switchToggleable.isOn);
    self.targetButton.properties[@"passThruEnabled"] = @(self.switchMousePass.isOn);
    self.targetButton.properties[@"isSwipeable"] = @(self.switchSwipeable.isOn);

    NSMutableDictionary *newProperties = self.targetButton.properties.mutableCopy;

    for (NSString *key in self.oldProperties) {
        if ([self.oldProperties[key] isEqual:newProperties[key]]) {
            [newProperties removeObjectForKey:key];
        }
    }

    [(CustomControlsViewController *)self.presentingViewController
        doUpdateButton:self.targetButton from:self.oldProperties to:newProperties];
    self.oldProperties = nil;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)orientationValueChanged:(UISegmentedControl *)sender {
    ((ControlDrawer *)self.targetButton).drawerData[@"orientation"] =
        self.arrOrientation[sender.selectedSegmentIndex];
    [(ControlDrawer *)self.targetButton syncButtons];
}

- (void)sliderValueChanged:(DBNumberedSlider *)sender {
    if (sender.tag == TAG_SLIDER_STROKEWIDTH) {
        self.colorWellStroke.enabled = sender.value != 0;
        self.targetButton.properties[@"strokeWidth"] = @((NSInteger) self.sliderStrokeWidth.value);
    } else if (sender.tag == TAG_SLIDER_DEADZONE) {
        [sender setValue:(NSInteger)sender.value animated:NO];
        self.targetButton.properties[@"deadzone"] = @(sender.value / 100.0);
    } else if (sender.tag == TAG_SLIDER_SPRINT_THRESHOLD) {
        [sender setValue:(NSInteger)sender.value animated:NO];
        self.targetButton.properties[@"sprintThreshold"] = @(sender.value / 100.0);
    } else if (sender.tag == TAG_SLIDER_CAMERA_SENSITIVITY) {
        [sender setValue:(NSInteger)sender.value animated:NO];
        self.targetButton.properties[@"cameraSensitivity"] = @((NSInteger)sender.value);
    } else {
        [sender setValue:(NSInteger)sender.value animated:NO];
        self.targetButton.properties[@"cornerRadius"] = @((NSInteger) self.sliderCornerRadius.value);
        self.targetButton.properties[@"opacity"] = @(self.sliderOpacity.value / 100.0);
    }
    [self.targetButton update];
}

- (void)visibilityValueChanged:(UISegmentedControl *)sender {
    self.targetButton.properties[@"displayInGame"] = [NSNumber numberWithBool:sender.selectedSegmentIndex != VISIBILITY_IN_MENU];
    self.targetButton.properties[@"displayInMenu"] = [NSNumber numberWithBool:sender.selectedSegmentIndex != VISIBILITY_IN_GAME];
}

#pragma mark - UIPickerView stuff
- (UIView *)pickerView:(UIPickerView *)pickerView viewForRow:(NSInteger)row forComponent:(NSInteger)component reusingView:(UIView *)view
{
    UILabel *label = (UILabel *)view;
    if (label == nil) {
        label = [UILabel new];
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.5;
        label.textAlignment = NSTextAlignmentCenter;
    }
    label.text = [self pickerView:pickerView titleForRow:row forComponent:component];

    return label;
}

- (void)pickerView:(UIPickerView *)pickerView didSelectRow:(NSInteger)row inComponent:(NSInteger)component {
    NSMutableArray *keycodes = [self targetKeycodes];
    NSMutableArray *names = [NSMutableArray array];
    for (int i = 0; i < 4; i++) {
        NSInteger selectedRow = [self.pickerMapping selectedRowInComponent:i];
        if (selectedRow < 0 || selectedRow >= (NSInteger)self.keyValueMap.count) {
            [names addObject:@""];
            continue;
        }
        [names addObject:self.keyCodeMap[selectedRow]];
        keycodes[i] = self.keyValueMap[selectedRow];
    }

    self.editMapping.text = [NSString stringWithFormat:@"1: %@\n2: %@\n3: %@\n4: %@",
        names[0],
        names[1],
        names[2],
        names[3]
    ];
}

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView *)thePickerView {
    return 4;
}

- (NSInteger)pickerView:(UIPickerView *)pickerView numberOfRowsInComponent:(NSInteger)component {
    return self.keyCodeMap.count;
}

- (NSString *)pickerView:(UIPickerView *)pickerView titleForRow:(NSInteger)row forComponent:(NSInteger)component {
    return self.keyCodeMap[row];
}

- (void)closeTextField {
    [self.editMapping endEditing:YES];
}

@end
