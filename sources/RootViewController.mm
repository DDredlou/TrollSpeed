//
//  RootViewController.mm
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import <notify.h>

#import "HUDHelper.h"
#import "MainButton.h"
#import "MainApplication.h"
#import "HUDPresetPosition.h"
#import "RootViewController.h"
#import "UIApplication+Private.h"
#import "HUDRootViewController.h"
#import "TSCellularStats.h"

#define HUD_TRANSITION_DURATION 0.25

static BOOL _gShouldToggleHUDAfterLaunch = NO;
static const CGFloat _gTopButtonConstraintsConstantCompact = 16.f;
static const CGFloat _gTopButtonConstraintsConstantRegular = 28.f;
static const CGFloat _gTopButtonConstraintsConstantRegularPad = 46.f;
static const CGFloat _gAuthorLabelBottomConstraintConstantCompact = -20.f;
static const CGFloat _gAuthorLabelBottomConstraintConstantRegular = -80.f;

#pragma mark - Quota parsing helpers

static NSString *TSQuotaTrimNumber(double v)
{
    NSString *s = [NSString stringWithFormat:@"%.2f", v];
    while ([s hasSuffix:@"0"]) s = [s substringToIndex:s.length - 1];
    if ([s hasSuffix:@"."]) s = [s substringToIndex:s.length - 1];
    return s;
}

static NSString *TSFormatQuotaMB(double mb)
{
    if (mb >= 1024.0) return [NSString stringWithFormat:@"%@ GB", TSQuotaTrimNumber(mb / 1024.0)];
    if (mb > 0 && mb < 1.0) return [NSString stringWithFormat:@"%@ KB", TSQuotaTrimNumber(mb * 1024.0)];
    return [NSString stringWithFormat:@"%@ MB", TSQuotaTrimNumber(mb)];
}

/// Parse "5g", "5 GB", "512k", "10m", "1024" (bare number = MB). Returns MB, or -1 if invalid.
static double TSParseQuotaMB(NSString *text)
{
    NSString *s = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (s.length == 0) return -1;
    NSScanner *scanner = [NSScanner scannerWithString:s];
    double value = 0;
    if (![scanner scanDouble:&value]) return -1;
    [scanner scanCharactersFromSet:[NSCharacterSet whitespaceCharacterSet] intoString:NULL];
    NSString *unit = [[s substringFromIndex:scanner.scanLocation] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (unit.length == 0) return value;
    if ([unit isEqualToString:@"k"] || [unit isEqualToString:@"kb"]) return value / 1024.0;
    if ([unit isEqualToString:@"m"] || [unit isEqualToString:@"mb"]) return value;
    if ([unit isEqualToString:@"g"] || [unit isEqualToString:@"gb"]) return value * 1024.0;
    if ([unit isEqualToString:@"b"]) return value / 1048576.0;
    return -1;
}

@implementation RootViewController {
    NSMutableDictionary *_userDefaults;
    MainButton *_mainButton;
    UIButton *_settingsButton;
    UIScrollView *_statsScrollView;
    UIStackView *_statsPanel;
    UILabel *_todayValueLabel;
    UILabel *_monthValueLabel;
    UILabel *_quotaStatusLabel;
    UISwitch *_quotaSwitch;
    UITextField *_quotaField;
    UILabel *_dailyQuotaStatusLabel;
    UISwitch *_dailyQuotaSwitch;
    UITextField *_dailyQuotaField;
    NSTimer *_statsRefreshTimer;
    UIButton *_topLeftButton;
    UIButton *_topRightButton;
    UIButton *_topCenterButton;
    UIButton *_topCenterMostButton;
    UILabel *_authorLabel;
    UIStackView *_usageChipRow;
    NSArray<UIButton *> *_usageChips;
    BOOL _supportsCenterMost;
    NSLayoutConstraint *_topLeftConstraint;
    NSLayoutConstraint *_topRightConstraint;
    NSLayoutConstraint *_topCenterConstraint;
    NSLayoutConstraint *_authorLabelBottomConstraint;
    NSLayoutConstraint *_mainButtonCenterYConstraint;
    NSLayoutConstraint *_usageChipRowBottomConstraint;   // regular: above the HUD button
    NSLayoutConstraint *_usageChipRowTopConstraint;      // compact: below the HUD button
    BOOL _isRemoteHUDActive;
    HUDRootViewController *_localHUDRootViewController;  // Only for debugging
    UIImpactFeedbackGenerator *_impactFeedbackGenerator;
}

+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag
{
    _gShouldToggleHUDAfterLaunch = flag;
}

+ (BOOL)shouldToggleHUDAfterLaunch
{
    return _gShouldToggleHUDAfterLaunch;
}

- (BOOL)isHUDEnabled
{
    return IsHUDEnabled();
}

- (void)setHUDEnabled:(BOOL)enabled
{
    SetHUDEnabled(enabled);
}

- (void)registerNotifications
{
    int token;
    notify_register_dispatch(NOTIFY_RELOAD_APP, &token, dispatch_get_main_queue(), ^(int token) {
        [self loadUserDefaults:YES];
    });

    int statsToken;
    notify_register_dispatch(NOTIFY_RELOAD_STATS, &statsToken, dispatch_get_main_queue(), ^(int token) {
        [self refreshStats];
    });
    notify_register_dispatch(NOTIFY_STATS_UPDATED, &statsToken, dispatch_get_main_queue(), ^(int token) {
        [self refreshStats];
    });
    notify_register_dispatch(NOTIFY_RELOAD_HUD, &statsToken, dispatch_get_main_queue(), ^(int token) {
        [self reloadUsageChipState];
    });

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(toggleHUDNotificationReceived:) name:kToggleHUDAfterLaunchNotificationName object:nil];
}

- (void)loadView
{
    CGRect bounds = UIScreen.mainScreen.bounds;

    self.view = [[UIView alloc] initWithFrame:bounds];
    self.view.backgroundColor = [UIColor colorWithRed:0.0f / 255.0f green:0.0f / 255.0f blue:0.0f / 255.0f alpha:.580f / 1.0f];  // rgba(0, 0, 0, 0.580)

    self.backgroundView = [[UIView alloc] initWithFrame:bounds];
    self.backgroundView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundView.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor * _Nonnull(UITraitCollection * _Nonnull traitCollection) {
        if ([traitCollection userInterfaceStyle] == UIUserInterfaceStyleDark) {
            return [UIColor colorWithRed:28/255.0 green:74/255.0 blue:82/255.0 alpha:1.0];  // rgba(28, 74, 82, 1.0)
        } else {
            return [UIColor colorWithRed:26/255.0 green:188/255.0 blue:156/255.0 alpha:1.0];  // rgba(26, 188, 156, 1.0)
        }
    }];
    [self.view addSubview:self.backgroundView];

    _topLeftButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_topLeftButton setTintColor:[UIColor whiteColor]];
    [_topLeftButton addTarget:self action:@selector(tapTopLeftButton:) forControlEvents:UIControlEventTouchUpInside];
    [_topLeftButton setImage:[UIImage systemImageNamed:@"arrow.up.left"] forState:UIControlStateNormal];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [_topLeftButton setAdjustsImageWhenHighlighted:NO];
#pragma clang diagnostic pop
    [self.backgroundView addSubview:_topLeftButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_topLeftButton setConfiguration:config];
    }
    UILayoutGuide *safeArea = self.backgroundView.safeAreaLayoutGuide;
    [_topLeftButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _topLeftConstraint = [_topLeftButton.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:_gTopButtonConstraintsConstantRegular];
    [NSLayoutConstraint activateConstraints:@[
        _topLeftConstraint,
        [_topLeftButton.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor constant:20.0f],
        [_topLeftButton.widthAnchor constraintEqualToConstant:40.0f],
        [_topLeftButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    _topRightButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_topRightButton setTintColor:[UIColor whiteColor]];
    [_topRightButton addTarget:self action:@selector(tapTopRightButton:) forControlEvents:UIControlEventTouchUpInside];
    [_topRightButton setImage:[UIImage systemImageNamed:@"arrow.up.right"] forState:UIControlStateNormal];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [_topRightButton setAdjustsImageWhenHighlighted:NO];
#pragma clang diagnostic pop
    [self.backgroundView addSubview:_topRightButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_topRightButton setConfiguration:config];
    }
    [_topRightButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _topRightConstraint = [_topRightButton.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:_gTopButtonConstraintsConstantRegular];
    [NSLayoutConstraint activateConstraints:@[
        _topRightConstraint,
        [_topRightButton.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:-20.0f],
        [_topRightButton.widthAnchor constraintEqualToConstant:40.0f],
        [_topRightButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    _topCenterButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_topCenterButton setTintColor:[UIColor whiteColor]];
    [_topCenterButton addTarget:self action:@selector(tapTopCenterButton:) forControlEvents:UIControlEventTouchUpInside];
    [_topCenterButton setImage:[UIImage systemImageNamed:@"arrow.up"] forState:UIControlStateNormal];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [_topCenterButton setAdjustsImageWhenHighlighted:NO];
#pragma clang diagnostic pop
    [self.backgroundView addSubview:_topCenterButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_topCenterButton setConfiguration:config];
    }
    [_topCenterButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _topCenterConstraint = [_topCenterButton.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:_gTopButtonConstraintsConstantRegular];
    [NSLayoutConstraint activateConstraints:@[
        _topCenterConstraint,
        [_topCenterButton.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_topCenterButton.widthAnchor constraintEqualToConstant:40.0f],
        [_topCenterButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    [self reloadModeButtonState];

    _mainButton = [MainButton buttonWithType:UIButtonTypeSystem];
    [_mainButton setTintColor:[UIColor whiteColor]];
    [_mainButton addTarget:self action:@selector(tapMainButton:) forControlEvents:UIControlEventTouchUpInside];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
        [config setTitleTextAttributesTransformer:^NSDictionary <NSAttributedStringKey, id> * _Nonnull(NSDictionary <NSAttributedStringKey, id> * _Nonnull textAttributes) {
            NSMutableDictionary *newAttributes = [textAttributes mutableCopy];
            [newAttributes setObject:[UIFont boldSystemFontOfSize:32.0] forKey:NSFontAttributeName];
            return newAttributes;
        }];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_mainButton setConfiguration:config];
    }
    else
    {
        [_mainButton.titleLabel setFont:[UIFont boldSystemFontOfSize:32.0]];
    }
    [self.backgroundView addSubview:_mainButton];

    [_mainButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    _mainButtonCenterYConstraint = [_mainButton.centerYAnchor constraintEqualToAnchor:self.backgroundView.centerYAnchor constant:-160];
    [NSLayoutConstraint activateConstraints:@[
        [_mainButton.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        _mainButtonCenterYConstraint,
    ]];

    /* Four independent usage-item toggles, one row above the HUD button. */
    _usageChips = @[
        [self usageChipButtonWithTitle:NSLocalizedString(@"Today Used", nil) tag:0],
        [self usageChipButtonWithTitle:NSLocalizedString(@"Today Left", nil) tag:1],
        [self usageChipButtonWithTitle:NSLocalizedString(@"Month Used", nil) tag:2],
        [self usageChipButtonWithTitle:NSLocalizedString(@"Month Left", nil) tag:3],
    ];
    _usageChipRow = [[UIStackView alloc] initWithArrangedSubviews:_usageChips];
    _usageChipRow.axis = UILayoutConstraintAxisHorizontal;
    _usageChipRow.distribution = UIStackViewDistributionFillEqually;
    _usageChipRow.spacing = 6;
    _usageChipRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.backgroundView addSubview:_usageChipRow];
    /* Two mutually exclusive anchors: above the HUD button in portrait, below it
       in compact height so the row never gets pushed off-screen. */
    _usageChipRowBottomConstraint = [_usageChipRow.bottomAnchor constraintEqualToAnchor:_mainButton.topAnchor constant:-12];
    _usageChipRowTopConstraint = [_usageChipRow.topAnchor constraintEqualToAnchor:_mainButton.bottomAnchor constant:12];
    _usageChipRowTopConstraint.active = NO;
    [NSLayoutConstraint activateConstraints:@[
        [_usageChipRow.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor constant:20],
        [_usageChipRow.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:-20],
        _usageChipRowBottomConstraint,
        [_usageChipRow.bottomAnchor constraintLessThanOrEqualToAnchor:safeArea.bottomAnchor constant:-8],
    ]];
    [self reloadUsageChipState];

    _settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_settingsButton setTintColor:[UIColor whiteColor]];
    [_settingsButton addTarget:self action:@selector(tapSettingsButton:) forControlEvents:UIControlEventTouchUpInside];
    [_settingsButton setImage:[UIImage systemImageNamed:@"gear"] forState:UIControlStateNormal];
    [self.backgroundView addSubview:_settingsButton];
    if (@available(iOS 15.0, *))
    {
        UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
        [config setCornerStyle:UIButtonConfigurationCornerStyleLarge];
        [_settingsButton setConfiguration:config];
    }
    [_settingsButton setTranslatesAutoresizingMaskIntoConstraints:NO];
    [NSLayoutConstraint activateConstraints:@[
        [_settingsButton.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor constant:-20.0f],
        [_settingsButton.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
        [_settingsButton.widthAnchor constraintEqualToConstant:40.0f],
        [_settingsButton.heightAnchor constraintEqualToConstant:40.0f],
    ]];

    _authorLabel = [[UILabel alloc] init];
    [_authorLabel setNumberOfLines:0];
    [_authorLabel setTextAlignment:NSTextAlignmentCenter];
    [_authorLabel setTextColor:[UIColor whiteColor]];
    [_authorLabel setFont:[UIFont systemFontOfSize:14.0]];
    [_authorLabel sizeToFit];
    [self.backgroundView addSubview:_authorLabel];

    _authorLabelBottomConstraint = [_authorLabel.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor constant:_gAuthorLabelBottomConstraintConstantRegular];
    [_authorLabel setTranslatesAutoresizingMaskIntoConstraints:NO];
    [NSLayoutConstraint activateConstraints:@[
        _authorLabelBottomConstraint,
        [_authorLabel.centerXAnchor constraintEqualToAnchor:safeArea.centerXAnchor],
    ]];

    UITapGestureRecognizer *authorTapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapAuthorLabel:)];
    [_authorLabel setUserInteractionEnabled:YES];
    [_authorLabel addGestureRecognizer:authorTapGesture];

    /* Inline cellular stats panel, visible directly on the home page. */
    _todayValueLabel = [self statsValueLabel];
    _monthValueLabel = [self statsValueLabel];
    UIButton *resetTodayButton = [self statsSmallButtonWithTitle:NSLocalizedString(@"Reset", nil) action:@selector(tapResetToday)];
    UIButton *resetMonthButton = [self statsSmallButtonWithTitle:NSLocalizedString(@"Reset", nil) action:@selector(tapResetMonth)];

    UILabel *quotaTitle = [[UILabel alloc] init];
    quotaTitle.text = NSLocalizedString(@"Monthly Data Limit", nil);
    quotaTitle.font = [UIFont boldSystemFontOfSize:15];
    quotaTitle.textColor = [UIColor whiteColor];
    _quotaSwitch = [[UISwitch alloc] init];
    [_quotaSwitch addTarget:self action:@selector(quotaSwitchChanged) forControlEvents:UIControlEventValueChanged];
    UIStackView *quotaRow = [[UIStackView alloc] initWithArrangedSubviews:@[quotaTitle, _quotaSwitch]];
    quotaRow.axis = UILayoutConstraintAxisHorizontal;
    quotaRow.alignment = UIStackViewAlignmentCenter;

    _quotaField = [[UITextField alloc] init];
    _quotaField.placeholder = NSLocalizedString(@"Limit (e.g. 5G, 512M)", nil);
    _quotaField.keyboardType = UIKeyboardTypeASCIICapable;
    _quotaField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _quotaField.autocorrectionType = UITextAutocorrectionTypeNo;
    _quotaField.borderStyle = UITextBorderStyleRoundedRect;
    _quotaField.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
    _quotaField.returnKeyType = UIReturnKeyDone;
    [_quotaField addTarget:self action:@selector(dismissKeyboard) forControlEvents:UIControlEventEditingDidEndOnExit];
    _quotaField.translatesAutoresizingMaskIntoConstraints = NO;
    [_quotaField.heightAnchor constraintEqualToConstant:34].active = YES;
    UIButton *saveButton = [self statsSmallButtonWithTitle:NSLocalizedString(@"Save", nil) action:@selector(tapSaveQuota)];
    UIStackView *quotaInputRow = [[UIStackView alloc] initWithArrangedSubviews:@[_quotaField, saveButton]];
    quotaInputRow.axis = UILayoutConstraintAxisHorizontal;
    quotaInputRow.spacing = 10;
    quotaInputRow.alignment = UIStackViewAlignmentCenter;

    _quotaStatusLabel = [[UILabel alloc] init];
    _quotaStatusLabel.numberOfLines = 0;
    _quotaStatusLabel.font = [UIFont systemFontOfSize:12];
    _quotaStatusLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];

    UIStackView *quotaCard = [[UIStackView alloc] initWithArrangedSubviews:@[quotaRow, quotaInputRow, _quotaStatusLabel]];
    quotaCard.axis = UILayoutConstraintAxisVertical;
    quotaCard.spacing = 8;
    quotaCard.layoutMarginsRelativeArrangement = YES;
    quotaCard.layoutMargins = UIEdgeInsetsMake(10, 12, 10, 12);
    quotaCard.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
    quotaCard.layer.cornerRadius = 12;

    /* Daily quota card (daily-rental plans). */
    UILabel *dailyQuotaTitle = [[UILabel alloc] init];
    dailyQuotaTitle.text = NSLocalizedString(@"Daily Data Limit", nil);
    dailyQuotaTitle.font = [UIFont boldSystemFontOfSize:15];
    dailyQuotaTitle.textColor = [UIColor whiteColor];
    _dailyQuotaSwitch = [[UISwitch alloc] init];
    [_dailyQuotaSwitch addTarget:self action:@selector(dailyQuotaSwitchChanged) forControlEvents:UIControlEventValueChanged];
    UIStackView *dailyQuotaRow = [[UIStackView alloc] initWithArrangedSubviews:@[dailyQuotaTitle, _dailyQuotaSwitch]];
    dailyQuotaRow.axis = UILayoutConstraintAxisHorizontal;
    dailyQuotaRow.alignment = UIStackViewAlignmentCenter;

    _dailyQuotaField = [[UITextField alloc] init];
    _dailyQuotaField.placeholder = NSLocalizedString(@"Limit (e.g. 5G, 512M)", nil);
    _dailyQuotaField.keyboardType = UIKeyboardTypeASCIICapable;
    _dailyQuotaField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _dailyQuotaField.autocorrectionType = UITextAutocorrectionTypeNo;
    _dailyQuotaField.borderStyle = UITextBorderStyleRoundedRect;
    _dailyQuotaField.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
    _dailyQuotaField.returnKeyType = UIReturnKeyDone;
    [_dailyQuotaField addTarget:self action:@selector(dismissKeyboard) forControlEvents:UIControlEventEditingDidEndOnExit];
    _dailyQuotaField.translatesAutoresizingMaskIntoConstraints = NO;
    [_dailyQuotaField.heightAnchor constraintEqualToConstant:34].active = YES;
    UIButton *saveDailyButton = [self statsSmallButtonWithTitle:NSLocalizedString(@"Save", nil) action:@selector(tapSaveDailyQuota)];
    UIStackView *dailyQuotaInputRow = [[UIStackView alloc] initWithArrangedSubviews:@[_dailyQuotaField, saveDailyButton]];
    dailyQuotaInputRow.axis = UILayoutConstraintAxisHorizontal;
    dailyQuotaInputRow.spacing = 10;
    dailyQuotaInputRow.alignment = UIStackViewAlignmentCenter;

    _dailyQuotaStatusLabel = [[UILabel alloc] init];
    _dailyQuotaStatusLabel.numberOfLines = 0;
    _dailyQuotaStatusLabel.font = [UIFont systemFontOfSize:12];
    _dailyQuotaStatusLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];

    UIStackView *dailyQuotaCard = [[UIStackView alloc] initWithArrangedSubviews:@[dailyQuotaRow, dailyQuotaInputRow, _dailyQuotaStatusLabel]];
    dailyQuotaCard.axis = UILayoutConstraintAxisVertical;
    dailyQuotaCard.spacing = 8;
    dailyQuotaCard.layoutMarginsRelativeArrangement = YES;
    dailyQuotaCard.layoutMargins = UIEdgeInsetsMake(10, 12, 10, 12);
    dailyQuotaCard.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
    dailyQuotaCard.layer.cornerRadius = 12;

    _statsPanel = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self statsCardWithTitle:NSLocalizedString(@"Today", nil) valueLabel:_todayValueLabel accessory:resetTodayButton],
        dailyQuotaCard,
        [self statsCardWithTitle:NSLocalizedString(@"This Month", nil) valueLabel:_monthValueLabel accessory:resetMonthButton],
        quotaCard,
    ]];
    _statsPanel.axis = UILayoutConstraintAxisVertical;
    _statsPanel.spacing = 10;
    _statsPanel.translatesAutoresizingMaskIntoConstraints = NO;

    /* The stats panel lives in a scroll view so the keyboard can never cover the quota fields. */
    _statsScrollView = [[UIScrollView alloc] init];
    _statsScrollView.showsVerticalScrollIndicator = NO;
    _statsScrollView.showsHorizontalScrollIndicator = NO;
    _statsScrollView.alwaysBounceVertical = YES;
    _statsScrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeNone;
    _statsScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.backgroundView addSubview:_statsScrollView];
    [_statsScrollView addSubview:_statsPanel];

    UILayoutGuide *scrollContent = _statsScrollView.contentLayoutGuide;
    UILayoutGuide *scrollFrame = _statsScrollView.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_statsScrollView.topAnchor constraintEqualToAnchor:_mainButton.bottomAnchor constant:24],
        [_statsScrollView.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor constant:20],
        [_statsScrollView.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:-20],
        [_statsScrollView.bottomAnchor constraintEqualToAnchor:_authorLabel.topAnchor constant:-12],

        [_statsPanel.topAnchor constraintEqualToAnchor:scrollContent.topAnchor],
        [_statsPanel.leadingAnchor constraintEqualToAnchor:scrollContent.leadingAnchor],
        [_statsPanel.trailingAnchor constraintEqualToAnchor:scrollContent.trailingAnchor],
        [_statsPanel.bottomAnchor constraintEqualToAnchor:scrollContent.bottomAnchor],
        [_statsPanel.widthAnchor constraintEqualToAnchor:scrollFrame.widthAnchor],
    ]];

    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    dismissTap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:dismissTap];

    [self verticalSizeClassUpdated];
    [self reloadMainButtonState];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _supportsCenterMost = CGRectGetMinY(self.view.window.safeAreaLayoutGuide.layoutFrame) >= 51;
    if (_statsScrollView && !_statsScrollView.hidden && !CGRectIsEmpty(_authorLabel.frame)) {
        BOOL overlap = CGRectGetMaxY(_statsScrollView.frame) > CGRectGetMinY(_authorLabel.frame) - 8;
        [_authorLabel setHidden:overlap];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];

    _impactFeedbackGenerator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardFrameWillChange:) name:UIKeyboardWillChangeFrameNotification object:nil];

    [self registerNotifications];
    [self loadQuotaSettings];
    [self refreshStats];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_statsRefreshTimer invalidate];
    _statsRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(refreshStats) userInfo:nil repeats:YES];
    [self toggleHUDAfterLaunch];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_statsRefreshTimer invalidate];
    _statsRefreshTimer = nil;
}

- (void)toggleHUDNotificationReceived:(NSNotification *)notification {
    NSString *toggleAction = notification.userInfo[kToggleHUDAfterLaunchNotificationActionKey];
    if (!toggleAction) {
        [self toggleHUDAfterLaunch];
    } else if ([toggleAction isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOn]) {
        [self toggleOnHUDAfterLaunch];
    } else if ([toggleAction isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOff]) {
        [self toggleOffHUDAfterLaunch];
    }
}

- (void)toggleHUDAfterLaunch {
    if ([RootViewController shouldToggleHUDAfterLaunch]) {
        [RootViewController setShouldToggleHUDAfterLaunch:NO];
        [self tapMainButton:_mainButton];
        [[UIApplication sharedApplication] suspend];
    }
}

- (void)toggleOnHUDAfterLaunch {
    if ([RootViewController shouldToggleHUDAfterLaunch]) {
        [RootViewController setShouldToggleHUDAfterLaunch:NO];
        if (!_isRemoteHUDActive) {
            [self tapMainButton:_mainButton];
        }
        [[UIApplication sharedApplication] suspend];
    }
}

- (void)toggleOffHUDAfterLaunch {
    if ([RootViewController shouldToggleHUDAfterLaunch]) {
        [RootViewController setShouldToggleHUDAfterLaunch:NO];
        if (_isRemoteHUDActive) {
            [self tapMainButton:_mainButton];
        }
        [[UIApplication sharedApplication] suspend];
    }
}

- (void)motionEnded:(UIEventSubtype)motion withEvent:(UIEvent *)event {
    if (motion == UIEventSubtypeMotionShake) {
        UIAlertController *alertController = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Developer Area", nil) message:NSLocalizedString(@"Choose an action below.", nil) preferredStyle:UIAlertControllerStyleAlert];
        [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Dismiss", nil) style:UIAlertActionStyleCancel handler:nil]];
        [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Reset Settings", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
            [self resetUserDefaults];
        }]];
#if DEBUG && !TARGET_OS_SIMULATOR
        [alertController addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Memory Pressure", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
            SimulateMemoryPressure();
        }]];
#endif
        [self presentViewController:alertController animated:YES completion:nil];
    }
}

- (void)resetUserDefaults
{
    // Reset user defaults
    NSString *bundleIdentifier = [[NSBundle mainBundle] bundleIdentifier];
    if (bundleIdentifier) {
        [GetStandardUserDefaults() removePersistentDomainForName:bundleIdentifier];
        [GetStandardUserDefaults() synchronize];
    }

    // Reset custom user defaults
    BOOL removed = [[NSFileManager defaultManager] removeItemAtPath:(JBROOT_PATH_NSSTRING(USER_DEFAULTS_PATH)) error:nil];
    if (removed)
    {
        // Terminate HUD
        [self setHUDEnabled:NO];

        // Terminate App
        [[UIApplication sharedApplication] terminateWithSuccess];
    }
}

- (void)loadUserDefaults:(BOOL)forceReload
{
    if (forceReload || !_userDefaults) {
        _userDefaults = [[NSDictionary dictionaryWithContentsOfFile:(JBROOT_PATH_NSSTRING(USER_DEFAULTS_PATH))] mutableCopy] ?: [NSMutableDictionary dictionary];
    }
}

- (void)saveUserDefaults
{
    [_userDefaults writeToFile:(JBROOT_PATH_NSSTRING(USER_DEFAULTS_PATH)) atomically:YES];
    notify_post(NOTIFY_RELOAD_HUD);
}

- (BOOL)isLandscapeOrientation
{
    UIInterfaceOrientation orientation;
    orientation = self.view.window.windowScene.interfaceOrientation;
    BOOL isLandscape;
    if (orientation == UIInterfaceOrientationUnknown) {
        isLandscape = CGRectGetWidth(self.view.bounds) > CGRectGetHeight(self.view.bounds);
    } else {
        isLandscape = UIInterfaceOrientationIsLandscape(orientation);
    }
    return isLandscape;
}

- (HUDUserDefaultsKey)selectedModeKeyForCurrentOrientation
{
    return [self isLandscapeOrientation] ? HUDUserDefaultsKeySelectedModeLandscape : HUDUserDefaultsKeySelectedMode;
}

- (HUDPresetPosition)selectedModeForCurrentOrientation
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:[self selectedModeKeyForCurrentOrientation]];
    return mode != nil ? (HUDPresetPosition)[mode integerValue] : HUDPresetPositionTopCenter;
}

- (void)setSelectedModeForCurrentOrientation:(HUDPresetPosition)selectedMode
{
    [self loadUserDefaults:NO];
    // Remove some keys that are not persistent
    if ([self isLandscapeOrientation]) {
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentLandscapePositionY];
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentLandscapePositionX];
    } else {
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentPositionY];
        [_userDefaults removeObjectForKey:HUDUserDefaultsKeyCurrentPositionX];
    }
    [_userDefaults setObject:@(selectedMode) forKey:[self selectedModeKeyForCurrentOrientation]];
    [self saveUserDefaults];
}

- (BOOL)passthroughMode
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyPassthroughMode];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setPassthroughMode:(BOOL)passthroughMode
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(passthroughMode) forKey:HUDUserDefaultsKeyPassthroughMode];
    [self saveUserDefaults];
}

- (BOOL)singleLineMode
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeySingleLineMode];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setSingleLineMode:(BOOL)singleLineMode
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(singleLineMode) forKey:HUDUserDefaultsKeySingleLineMode];
    [self saveUserDefaults];
}

- (BOOL)usesBitrate
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesBitrate];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesBitrate:(BOOL)usesBitrate
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesBitrate) forKey:HUDUserDefaultsKeyUsesBitrate];
    [self saveUserDefaults];
}

- (BOOL)usesArrowPrefixes
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesArrowPrefixes];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesArrowPrefixes:(BOOL)usesArrowPrefixes
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesArrowPrefixes) forKey:HUDUserDefaultsKeyUsesArrowPrefixes];
    [self saveUserDefaults];
}

- (BOOL)usesLargeFont
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesLargeFont];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesLargeFont:(BOOL)usesLargeFont
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesLargeFont) forKey:HUDUserDefaultsKeyUsesLargeFont];
    [self saveUserDefaults];
}

- (BOOL)usesRotation
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesRotation];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesRotation:(BOOL)usesRotation
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesRotation) forKey:HUDUserDefaultsKeyUsesRotation];
    [self saveUserDefaults];
}

- (BOOL)usesInvertedColor
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyUsesInvertedColor];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setUsesInvertedColor:(BOOL)usesInvertedColor
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(usesInvertedColor) forKey:HUDUserDefaultsKeyUsesInvertedColor];
    [self saveUserDefaults];
}

- (BOOL)keepInPlace
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyKeepInPlace];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setKeepInPlace:(BOOL)keepInPlace
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(keepInPlace) forKey:HUDUserDefaultsKeyKeepInPlace];
    [self saveUserDefaults];
}

- (BOOL)hideAtSnapshot
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyHideAtSnapshot];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setHideAtSnapshot:(BOOL)hideAtSnapshot
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(hideAtSnapshot) forKey:HUDUserDefaultsKeyHideAtSnapshot];
    [self saveUserDefaults];
}

- (BOOL)displayMode
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:HUDUserDefaultsKeyDisplayMode];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)setDisplayMode:(BOOL)displayMode
{
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(displayMode) forKey:HUDUserDefaultsKeyDisplayMode];
    [self saveUserDefaults];
}

- (void)reloadMainButtonState
{
    _isRemoteHUDActive = [self isHUDEnabled];

    static NSAttributedString *hintAttributedString = nil;
    static NSAttributedString *creditsAttributedString = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *defaultAttributes = @{
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSFontAttributeName: [UIFont systemFontOfSize:14],
        };

        NSMutableParagraphStyle *creditsParaStyle = [[NSMutableParagraphStyle alloc] init];
        creditsParaStyle.lineHeightMultiple = 1.2;
        creditsParaStyle.alignment = NSTextAlignmentCenter;

        NSDictionary *creditsAttributes = @{
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSFontAttributeName: [UIFont systemFontOfSize:14],
            NSParagraphStyleAttributeName: creditsParaStyle,
        };

        NSString *hintText = NSLocalizedString(@"You can quit this app now.\nThe HUD will persist on your screen.", nil);
        hintAttributedString = [[NSAttributedString alloc] initWithString:hintText attributes:defaultAttributes];

        NSTextAttachment *githubIcon = [NSTextAttachment textAttachmentWithImage:[UIImage imageNamed:@"github-mark-white"]];
        [githubIcon setBounds:CGRectMake(0, 0, 14, 14)];

        NSTextAttachment *i18nIcon = [NSTextAttachment textAttachmentWithImage:[UIImage systemImageNamed:@"character.bubble.fill"]];
        [i18nIcon setBounds:CGRectMake(0, 0, 14, 14)];

        NSAttributedString *githubIconText = [NSAttributedString attributedStringWithAttachment:githubIcon];
        NSMutableAttributedString *githubIconTextFull = [[NSMutableAttributedString alloc] initWithAttributedString:githubIconText];
        [githubIconTextFull appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:creditsAttributes]];

        NSAttributedString *i18nIconText = [NSAttributedString attributedStringWithAttachment:i18nIcon];
        NSMutableAttributedString *i18nIconTextFull = [[NSMutableAttributedString alloc] initWithAttributedString:i18nIconText];
        [i18nIconTextFull appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:creditsAttributes]];

        NSString *creditsText = NSLocalizedString(@"Made with ♥ by @GITHUB@Lessica and @GITHUB@jmpews\nTranslation @TRANSLATION@", nil);
        NSMutableAttributedString *creditsAttributedText = [[NSMutableAttributedString alloc] initWithString:creditsText attributes:creditsAttributes];

        // replace all "@GITHUB@" with github icon
        NSRange atRange;

        atRange = [creditsAttributedText.string rangeOfString:@"@GITHUB@"];
        while (atRange.location != NSNotFound) {
            [creditsAttributedText replaceCharactersInRange:atRange withAttributedString:githubIconTextFull];
            atRange = [creditsAttributedText.string rangeOfString:@"@GITHUB@"];
        }

        // replace all "@TRANSLATION@" with character bubble
        atRange = [creditsAttributedText.string rangeOfString:@"@TRANSLATION@"];
        while (atRange.location != NSNotFound) {
            [creditsAttributedText replaceCharactersInRange:atRange withAttributedString:i18nIconTextFull];
            atRange = [creditsAttributedText.string rangeOfString:@"@TRANSLATION@"];
        }

        creditsAttributedString = creditsAttributedText;
    });

    __weak typeof(self) weakSelf = self;
    [UIView transitionWithView:self.backgroundView duration:HUD_TRANSITION_DURATION options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf->_mainButton setTitle:(strongSelf->_isRemoteHUDActive ? NSLocalizedString(@"Exit HUD", nil) : NSLocalizedString(@"Open HUD", nil)) forState:UIControlStateNormal];
        [strongSelf->_authorLabel setAttributedText:(strongSelf->_isRemoteHUDActive ? hintAttributedString : creditsAttributedString)];
    } completion:nil];
}

- (void)presentTopCenterMostHints
{
    if (!_isRemoteHUDActive) {
        return;
    }
    [_authorLabel setText:NSLocalizedString(@"Tap that button on the center again,\nto toggle ON/OFF “Dynamic Island” mode.", nil)];
}

- (BOOL)settingHighlightedWithKey:(NSString * _Nonnull)key
{
    [self loadUserDefaults:NO];
    NSNumber *mode = [_userDefaults objectForKey:key];
    return mode != nil ? [mode boolValue] : NO;
}

- (void)settingDidSelectWithKey:(NSString * _Nonnull)key
{
    BOOL highlighted = [self settingHighlightedWithKey:key];
    [_userDefaults setObject:@(!highlighted) forKey:key];
    [self saveUserDefaults];
}

- (void)reloadModeButtonState
{
    HUDPresetPosition selectedMode = [self selectedModeForCurrentOrientation];
    BOOL isCentered = (selectedMode == HUDPresetPositionTopCenter || selectedMode == HUDPresetPositionTopCenterMost);
    BOOL isCenteredMost = (selectedMode == HUDPresetPositionTopCenterMost);
    [_topLeftButton setSelected:(selectedMode == HUDPresetPositionTopLeft)];
    [_topCenterButton setSelected:isCentered];
    [_topRightButton setSelected:(selectedMode == HUDPresetPositionTopRight)];
    UIImage *topCenterImage = (isCenteredMost ? [UIImage systemImageNamed:@"arrow.up.to.line"] : [UIImage systemImageNamed:@"arrow.up"]);
    [_topCenterButton setImage:topCenterImage forState:UIControlStateNormal];
}

- (void)tapAuthorLabel:(UITapGestureRecognizer *)sender
{
    if (_isRemoteHUDActive) {
        return;
    }
    NSString *repoURLString = @"https://trollspeed.app";
    NSURL *repoURL = [NSURL URLWithString:repoURLString];
    [[UIApplication sharedApplication] openURL:repoURL options:@{} completionHandler:nil];
}

- (void)tapTopLeftButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapTopLeftButton:%{public}@]", sender);
    [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopLeft];
    [self reloadModeButtonState];
}

- (void)tapTopRightButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapTopRightButton:%{public}@]", sender);
    [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopRight];
    [self reloadModeButtonState];
}

- (void)tapTopCenterButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapTopCenterButton:%{public}@]", sender);
    HUDPresetPosition selectedMode = [self selectedModeForCurrentOrientation];
    BOOL isCenteredMost = (selectedMode == HUDPresetPositionTopCenterMost);
    if (!sender.isSelected || !_supportsCenterMost) {
        [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopCenter];
        if (_supportsCenterMost) {
            [self presentTopCenterMostHints];
        }
    } else {
        if (isCenteredMost) {
            [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopCenter];
        } else {
            [self setSelectedModeForCurrentOrientation:HUDPresetPositionTopCenterMost];
        }
    }
    [self reloadModeButtonState];
}

- (void)tapMainButton:(UIButton *)sender
{
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapMainButton:%{public}@]", sender);

    BOOL isNowEnabled = [self isHUDEnabled];
    [self setHUDEnabled:!isNowEnabled];
    isNowEnabled = !isNowEnabled;

    if (isNowEnabled)
    {
        dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);

        [_impactFeedbackGenerator prepare];
        int anyToken;
        __weak typeof(self) weakSelf = self;
        notify_register_dispatch(NOTIFY_LAUNCHED_HUD, &anyToken, dispatch_get_main_queue(), ^(int token) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            notify_cancel(token);
            [strongSelf->_impactFeedbackGenerator impactOccurred];
            dispatch_semaphore_signal(semaphore);
        });

        [self.backgroundView setUserInteractionEnabled:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            intptr_t timedOut = dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)));
            dispatch_async(dispatch_get_main_queue(), ^{
                if (timedOut) {
                    log_error(OS_LOG_DEFAULT, "Timed out waiting for HUD to launch");
                }
                [self reloadMainButtonState];
                [self.backgroundView setUserInteractionEnabled:YES];
            });
        });
    }
    else
    {
        [self.backgroundView setUserInteractionEnabled:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self reloadMainButtonState];
            [self.backgroundView setUserInteractionEnabled:YES];
        });
    }
}

- (void)tapSettingsButton:(UIButton *)sender
{
    if (![_mainButton isEnabled]) return;
    log_debug(OS_LOG_DEFAULT, "- [RootViewController tapSettingsButton:%{public}@]", sender);

    TSSettingsController *settingsViewController = [[TSSettingsController alloc] init];
    settingsViewController.delegate = self;
    settingsViewController.alreadyLaunched = _isRemoteHUDActive;

    SPLarkTransitioningDelegate *transitioningDelegate = [[SPLarkTransitioningDelegate alloc] init];
    settingsViewController.transitioningDelegate = transitioningDelegate;
    settingsViewController.modalPresentationStyle = UIModalPresentationCustom;
    settingsViewController.modalPresentationCapturesStatusBarAppearance = YES;
    [self presentViewController:settingsViewController animated:YES completion:nil];
}

- (void)tapStatsButton:(UIButton *)sender
{
    /* Stats are now shown inline on the home page; nothing to present. */
}

- (void)verticalSizeClassUpdated
{
    UIUserInterfaceSizeClass verticalClass = self.traitCollection.verticalSizeClass;
    BOOL isPad = ([[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPad);
    if (verticalClass == UIUserInterfaceSizeClassCompact) {
        CGFloat topConstant = _gTopButtonConstraintsConstantCompact;
        [_settingsButton setHidden:YES];
        [_statsScrollView setHidden:YES];
        [_statsPanel setHidden:YES];
        [_authorLabelBottomConstraint setConstant:_gAuthorLabelBottomConstraintConstantCompact];
        /* Landscape phone: center the HUD button and move the usage row below it,
           otherwise the button overlaps the arrow buttons and the row is off-screen. */
        [_mainButtonCenterYConstraint setConstant:0];
        _usageChipRowBottomConstraint.active = NO;
        _usageChipRowTopConstraint.active = YES;
        [_topLeftConstraint setConstant:topConstant];
        [_topRightConstraint setConstant:topConstant];
        [_topCenterConstraint setConstant:topConstant];
    } else {
        CGFloat topConstant = isPad ? _gTopButtonConstraintsConstantRegularPad : _gTopButtonConstraintsConstantRegular;
        [_settingsButton setHidden:NO];
        [_statsScrollView setHidden:NO];
        [_statsPanel setHidden:NO];
        [_authorLabelBottomConstraint setConstant:_gAuthorLabelBottomConstraintConstantRegular];
        [_mainButtonCenterYConstraint setConstant:-160];
        _usageChipRowTopConstraint.active = NO;
        _usageChipRowBottomConstraint.active = YES;
        [_topLeftConstraint setConstant:topConstant];
        [_topRightConstraint setConstant:topConstant];
        [_topCenterConstraint setConstant:topConstant];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection
{
    [self verticalSizeClassUpdated];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator
{
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];

    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>  _Nonnull context) {
        [self reloadModeButtonState];
    } completion:nil];
}

#pragma mark - Inline stats UI builders

- (UILabel *)statsValueLabel
{
    UILabel *label = [[UILabel alloc] init];
    label.font = [UIFont monospacedDigitSystemFontOfSize:20 weight:UIFontWeightBold];
    label.textColor = [UIColor whiteColor];
    label.text = @"--";
    return label;
}

- (UIButton *)statsSmallButtonWithTitle:(NSString *)title action:(SEL)action
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTintColor:[UIColor whiteColor]];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    button.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18];
    button.layer.cornerRadius = 8;
    button.contentEdgeInsets = UIEdgeInsetsMake(6, 12, 6, 12);
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

- (UIView *)statsCardWithTitle:(NSString *)title valueLabel:(UILabel *)valueLabel accessory:(UIView *)accessory
{
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = title;
    titleLabel.font = [UIFont boldSystemFontOfSize:14];
    titleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];

    UIStackView *textColumn = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, valueLabel]];
    textColumn.axis = UILayoutConstraintAxisVertical;
    textColumn.spacing = 2;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[textColumn, accessory]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.layoutMarginsRelativeArrangement = YES;
    row.layoutMargins = UIEdgeInsetsMake(10, 12, 10, 12);
    row.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
    row.layer.cornerRadius = 12;
    return row;
}

#pragma mark - Inline stats data

- (NSMutableDictionary *)statsDictionary
{
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:JBROOT_PATH_NSSTRING(STATS_PATH)];
    return disk ? [disk mutableCopy] : [NSMutableDictionary dictionary];
}

- (void)refreshStats
{
    NSDictionary *stats = [self statsDictionary];
    uint64_t day = [[stats objectForKey:@"dayBytes"] unsignedLongLongValue];
    uint64_t month = [[stats objectForKey:@"monthBytes"] unsignedLongLongValue];
    _todayValueLabel.text = TSFormattedBytes(day);
    _monthValueLabel.text = TSFormattedBytes(month);

    [self loadUserDefaults:NO];
    double monthQuotaMB = TSParseQuotaMB(_quotaField.text);
    if (monthQuotaMB < 0) monthQuotaMB = [[_userDefaults objectForKey:HUDUserDefaultsKeyCellularQuotaMB] doubleValue];
    [self updateQuotaStatus:_quotaStatusLabel enabled:_quotaSwitch.isOn quotaMB:monthQuotaMB usedBytes:month triggered:[[stats objectForKey:@"quotaTriggered"] boolValue]];

    double dailyQuotaMB = TSParseQuotaMB(_dailyQuotaField.text);
    if (dailyQuotaMB < 0) dailyQuotaMB = [[_userDefaults objectForKey:HUDUserDefaultsKeyDailyQuotaMB] doubleValue];
    [self updateQuotaStatus:_dailyQuotaStatusLabel enabled:_dailyQuotaSwitch.isOn quotaMB:dailyQuotaMB usedBytes:day triggered:[[stats objectForKey:@"dailyQuotaTriggered"] boolValue]];
}

- (void)updateQuotaStatus:(UILabel *)label enabled:(BOOL)enabled quotaMB:(double)quotaMB usedBytes:(uint64_t)used triggered:(BOOL)triggered
{
    if (!enabled || quotaMB <= 0) {
        label.text = NSLocalizedString(@"Limit is off.", nil);
        return;
    }
    uint64_t limitBytes = (uint64_t)(quotaMB * (1ULL << 20));
    NSString *usedStr = TSFormattedBytes(used);
    NSString *limitStr = TSFormattedBytes(limitBytes);
    if (triggered) {
        label.text = [NSString stringWithFormat:NSLocalizedString(@"Used %@ of %@. Limit reached — cellular data was turned off. Turn it back on in Settings > Cellular.", nil), usedStr, limitStr];
    } else if (used >= limitBytes) {
        label.text = [NSString stringWithFormat:NSLocalizedString(@"Used %@ of %@. Over limit — cellular data will be turned off while the HUD is running.", nil), usedStr, limitStr];
    } else {
        NSString *left = TSFormattedBytes(limitBytes - used);
        label.text = [NSString stringWithFormat:NSLocalizedString(@"Used %@ of %@ · %@ left", nil), usedStr, limitStr, left];
    }
}

#pragma mark - Usage chips

static NSArray<HUDUserDefaultsKey> *TSUsageChipKeys(void)
{
    static NSArray<HUDUserDefaultsKey> *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @[
            HUDUserDefaultsKeyUsageShowToday,
            HUDUserDefaultsKeyUsageShowTodayRemaining,
            HUDUserDefaultsKeyUsageShowMonth,
            HUDUserDefaultsKeyUsageShowMonthRemaining,
        ];
    });
    return keys;
}

- (UIButton *)usageChipButtonWithTitle:(NSString *)title tag:(NSInteger)tag
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button.titleLabel setFont:[UIFont boldSystemFontOfSize:11.0]];
    [button.titleLabel setAdjustsFontSizeToFitWidth:YES];
    [button.titleLabel setMinimumScaleFactor:0.7];
    button.tag = tag;
    button.layer.cornerRadius = 9;
    button.layer.borderWidth = 1;
    [button addTarget:self action:@selector(tapUsageChip:) forControlEvents:UIControlEventTouchUpInside];
    [button setTranslatesAutoresizingMaskIntoConstraints:NO];
    [[button.heightAnchor constraintEqualToConstant:30] setActive:YES];
    return button;
}

- (BOOL)usageChipValueForKey:(HUDUserDefaultsKey)key
{
    [self loadUserDefaults:NO];
    NSNumber *value = [_userDefaults objectForKey:key];
    return value != nil ? [value boolValue] : (key == HUDUserDefaultsKeyUsageShowToday || key == HUDUserDefaultsKeyUsageShowMonth);
}

- (void)reloadUsageChipState
{
    NSArray<HUDUserDefaultsKey> *keys = TSUsageChipKeys();
    for (UIButton *button in _usageChips) {
        NSUInteger index = (NSUInteger)button.tag;
        if (index >= keys.count) continue;
        BOOL on = [self usageChipValueForKey:keys[index]];
        UIColor *accent = [UIColor whiteColor];
        button.backgroundColor = on ? [accent colorWithAlphaComponent:0.30] : [UIColor clearColor];
        button.layer.borderColor = [accent colorWithAlphaComponent:(on ? 0.60 : 0.28)].CGColor;
        [button setTitleColor:[accent colorWithAlphaComponent:(on ? 1.0 : 0.62)] forState:UIControlStateNormal];
    }
}

- (void)tapUsageChip:(UIButton *)sender
{
    NSUInteger index = (NSUInteger)sender.tag;
    NSArray<HUDUserDefaultsKey> *keys = TSUsageChipKeys();
    if (index >= keys.count) return;
    BOOL on = [self usageChipValueForKey:keys[index]];
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(!on) forKey:keys[index]];
    [self saveUserDefaults];
    [self reloadUsageChipState];
}

#pragma mark - Stats

- (void)loadQuotaSettings
{
    [self loadUserDefaults:YES];
    _quotaSwitch.on = [[_userDefaults objectForKey:HUDUserDefaultsKeyCellularQuotaEnabled] boolValue];
    double quotaMB = [[_userDefaults objectForKey:HUDUserDefaultsKeyCellularQuotaMB] doubleValue];
    _quotaField.text = quotaMB > 0 ? TSFormatQuotaMB(quotaMB) : @"";
    _dailyQuotaSwitch.on = [[_userDefaults objectForKey:HUDUserDefaultsKeyDailyQuotaEnabled] boolValue];
    double dailyMB = [[_userDefaults objectForKey:HUDUserDefaultsKeyDailyQuotaMB] doubleValue];
    _dailyQuotaField.text = dailyMB > 0 ? TSFormatQuotaMB(dailyMB) : @"";
}

- (void)saveQuotaSettings
{
    double quotaMB = TSParseQuotaMB(_quotaField.text);
    if (quotaMB < 0) {
        if ([_quotaField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length == 0) quotaMB = 0;
        else return; /* invalid format: silently ignore */
    }
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(_quotaSwitch.isOn) forKey:HUDUserDefaultsKeyCellularQuotaEnabled];
    [_userDefaults setObject:@(quotaMB) forKey:HUDUserDefaultsKeyCellularQuotaMB];
    [self saveUserDefaults];
    _quotaField.text = quotaMB > 0 ? TSFormatQuotaMB(quotaMB) : @"";
}

- (void)saveDailyQuotaSettings
{
    double quotaMB = TSParseQuotaMB(_dailyQuotaField.text);
    if (quotaMB < 0) {
        if ([_dailyQuotaField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length == 0) quotaMB = 0;
        else return; /* invalid format: silently ignore */
    }
    [self loadUserDefaults:NO];
    [_userDefaults setObject:@(_dailyQuotaSwitch.isOn) forKey:HUDUserDefaultsKeyDailyQuotaEnabled];
    [_userDefaults setObject:@(quotaMB) forKey:HUDUserDefaultsKeyDailyQuotaMB];
    [self saveUserDefaults];
    _dailyQuotaField.text = quotaMB > 0 ? TSFormatQuotaMB(quotaMB) : @"";
}

#pragma mark - Inline stats actions

- (void)dismissKeyboard
{
    [self.view endEditing:YES];
}

#pragma mark - Keyboard avoidance

- (void)keyboardFrameWillChange:(NSNotification *)notification
{
    if (!_statsScrollView) return;

    NSDictionary *info = notification.userInfo;
    CGRect keyboardFrame = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    /* Keyboard frame arrives in screen coordinates, which match this full-screen window. */
    CGRect scrollFrameInWindow = [_statsScrollView convertRect:_statsScrollView.bounds toView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(scrollFrameInWindow) - CGRectGetMinY(keyboardFrame));
    CGFloat bottomInset = overlap > 0.0 ? overlap + 12.0 : 0.0;

    UIEdgeInsets insets = UIEdgeInsetsMake(0, 0, bottomInset, 0);
    _statsScrollView.contentInset = insets;
    _statsScrollView.verticalScrollIndicatorInsets = insets;

    UITextField *activeField = nil;
    if ([_quotaField isFirstResponder]) activeField = _quotaField;
    else if ([_dailyQuotaField isFirstResponder]) activeField = _dailyQuotaField;

    if (activeField) {
        CGRect rect = [activeField convertRect:activeField.bounds toView:_statsScrollView];
        rect = CGRectInset(rect, 0, -12.0);
        [_statsScrollView scrollRectToVisible:rect animated:YES];
    } else if (bottomInset <= 0.0) {
        [_statsScrollView setContentOffset:CGPointZero animated:YES];
    }
}

- (void)quotaSwitchChanged
{
    [self saveQuotaSettings];
    [self refreshStats];
}

- (void)dailyQuotaSwitchChanged
{
    [self saveDailyQuotaSettings];
    [self refreshStats];
}

- (void)tapSaveQuota
{
    [self dismissKeyboard];
    [self saveQuotaSettings];
    [self refreshStats];
}

- (void)tapSaveDailyQuota
{
    [self dismissKeyboard];
    [self saveDailyQuotaSettings];
    [self refreshStats];
}

- (void)tapResetToday
{
    [self confirmResetWithTitle:NSLocalizedString(@"Reset Today's Usage?", nil) month:NO];
}

- (void)tapResetMonth
{
    [self confirmResetWithTitle:NSLocalizedString(@"Reset This Month's Usage?", nil) month:YES];
}

- (void)confirmResetWithTitle:(NSString *)title month:(BOOL)month
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:NSLocalizedString(@"This cannot be undone.", nil) preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Reset", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        NSMutableDictionary *stats = [strongSelf statsDictionary];
        if (month) {
            [stats setObject:@0 forKey:@"monthBytes"];
            [stats setObject:@NO forKey:@"quotaTriggered"];
        } else {
            [stats setObject:@0 forKey:@"dayBytes"];
            [stats setObject:@NO forKey:@"dailyQuotaTriggered"];
        }
        [stats writeToFile:JBROOT_PATH_NSSTRING(STATS_PATH) atomically:YES];
        notify_post(NOTIFY_RELOAD_STATS);
        [strongSelf refreshStats];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
