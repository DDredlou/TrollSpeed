//
//  TSStatsViewController.mm
//  TrollSpeed
//
//  Cellular usage statistics & monthly quota settings.
//

#import <notify.h>

#import "TSStatsViewController.h"
#import "TSCellularStats.h"

@implementation TSStatsViewController {
    UILabel *_todayValueLabel;
    UILabel *_monthValueLabel;
    UILabel *_quotaStatusLabel;
    UISwitch *_quotaSwitch;
    UITextField *_quotaField;
    NSTimer *_refreshTimer;
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    self.view.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traitCollection) {
        if (traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return [UIColor colorWithRed:28/255.0 green:74/255.0 blue:82/255.0 alpha:1.0];
        } else {
            return [UIColor colorWithRed:26/255.0 green:188/255.0 blue:156/255.0 alpha:1.0];
        }
    }];

    UIScrollView *scrollView = [[UIScrollView alloc] init];
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:scrollView];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scrollView addSubview:stack];

    UILayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scrollView.topAnchor constraintEqualToAnchor:safeArea.topAnchor],
        [scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scrollView.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:scrollView.bottomAnchor constant:-30],
        [stack.leadingAnchor constraintEqualToAnchor:scrollView.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scrollView.trailingAnchor constant:-20],
        [stack.widthAnchor constraintEqualToAnchor:scrollView.widthAnchor constant:-40],
    ]];

    /* Header */
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = NSLocalizedString(@"Cellular Data", nil);
    titleLabel.font = [UIFont boldSystemFontOfSize:28];
    titleLabel.textColor = [UIColor whiteColor];

    UIButton *closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeButton setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    [closeButton setTintColor:[UIColor whiteColor]];
    [closeButton addTarget:self action:@selector(tapClose) forControlEvents:UIControlEventTouchUpInside];
    [closeButton.widthAnchor constraintEqualToConstant:36].active = YES;
    [closeButton.heightAnchor constraintEqualToConstant:36].active = YES;

    UIStackView *headerRow = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, closeButton]];
    headerRow.axis = UILayoutConstraintAxisHorizontal;
    headerRow.alignment = UIStackViewAlignmentCenter;
    [stack addArrangedSubview:headerRow];

    /* Today card */
    _todayValueLabel = [self valueLabel];
    UIButton *resetTodayButton = [self smallButtonWithTitle:NSLocalizedString(@"Reset", nil) action:@selector(tapResetToday)];
    [stack addArrangedSubview:[self cardWithTitle:NSLocalizedString(@"Today", nil) valueLabel:_todayValueLabel accessory:resetTodayButton]];

    /* Month card */
    _monthValueLabel = [self valueLabel];
    UIButton *resetMonthButton = [self smallButtonWithTitle:NSLocalizedString(@"Reset", nil) action:@selector(tapResetMonth)];
    [stack addArrangedSubview:[self cardWithTitle:NSLocalizedString(@"This Month", nil) valueLabel:_monthValueLabel accessory:resetMonthButton]];

    /* Quota card */
    UILabel *quotaTitle = [[UILabel alloc] init];
    quotaTitle.text = NSLocalizedString(@"Monthly Data Limit", nil);
    quotaTitle.font = [UIFont boldSystemFontOfSize:16];
    quotaTitle.textColor = [UIColor whiteColor];

    _quotaSwitch = [[UISwitch alloc] init];
    [_quotaSwitch addTarget:self action:@selector(quotaSwitchChanged) forControlEvents:UIControlEventValueChanged];

    UIStackView *quotaRow = [[UIStackView alloc] initWithArrangedSubviews:@[quotaTitle, _quotaSwitch]];
    quotaRow.axis = UILayoutConstraintAxisHorizontal;
    quotaRow.alignment = UIStackViewAlignmentCenter;

    _quotaField = [[UITextField alloc] init];
    _quotaField.placeholder = NSLocalizedString(@"Limit (MB)", nil);
    _quotaField.keyboardType = UIKeyboardTypeDecimalPad;
    _quotaField.borderStyle = UITextBorderStyleRoundedRect;
    _quotaField.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightRegular];
    _quotaField.translatesAutoresizingMaskIntoConstraints = NO;
    [_quotaField.heightAnchor constraintEqualToConstant:36].active = YES;

    UIButton *saveButton = [self smallButtonWithTitle:NSLocalizedString(@"Save", nil) action:@selector(tapSaveQuota)];
    UIStackView *quotaInputRow = [[UIStackView alloc] initWithArrangedSubviews:@[_quotaField, saveButton]];
    quotaInputRow.axis = UILayoutConstraintAxisHorizontal;
    quotaInputRow.spacing = 10;
    quotaInputRow.alignment = UIStackViewAlignmentCenter;

    _quotaStatusLabel = [[UILabel alloc] init];
    _quotaStatusLabel.numberOfLines = 0;
    _quotaStatusLabel.font = [UIFont systemFontOfSize:13];
    _quotaStatusLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];

    UIStackView *quotaCard = [[UIStackView alloc] initWithArrangedSubviews:@[quotaRow, quotaInputRow, _quotaStatusLabel]];
    quotaCard.axis = UILayoutConstraintAxisVertical;
    quotaCard.spacing = 12;
    quotaCard.layoutMarginsRelativeArrangement = YES;
    quotaCard.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    quotaCard.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
    quotaCard.layer.cornerRadius = 14;
    [stack addArrangedSubview:quotaCard];

    /* Footnote */
    UILabel *noteLabel = [[UILabel alloc] init];
    noteLabel.numberOfLines = 0;
    noteLabel.font = [UIFont systemFontOfSize:12];
    noteLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.7];
    noteLabel.text = NSLocalizedString(@"Statistics accumulate while the HUD is running (including when the screen is locked). When the monthly limit is reached, cellular data is turned off once; turn it back on manually in Settings > Cellular. Resetting the month or changing the limit re-arms the switch.", nil);
    [stack addArrangedSubview:noteLabel];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    tap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:tap];

    [self loadQuotaSettings];
    [self refreshStats];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(refreshStats) userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [_refreshTimer invalidate];
    _refreshTimer = nil;
}

#pragma mark - UI builders

- (UILabel *)valueLabel
{
    UILabel *label = [[UILabel alloc] init];
    label.font = [UIFont monospacedDigitSystemFontOfSize:24 weight:UIFontWeightBold];
    label.textColor = [UIColor whiteColor];
    label.text = @"--";
    return label;
}

- (UIButton *)smallButtonWithTitle:(NSString *)title action:(SEL)action
{
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTintColor:[UIColor whiteColor]];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    button.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18];
    button.layer.cornerRadius = 10;
    button.contentEdgeInsets = UIEdgeInsetsMake(8, 14, 8, 14);
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return button;
}

- (UIView *)cardWithTitle:(NSString *)title valueLabel:(UILabel *)valueLabel accessory:(UIView *)accessory
{
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = title;
    titleLabel.font = [UIFont boldSystemFontOfSize:16];
    titleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];

    UIStackView *textColumn = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, valueLabel]];
    textColumn.axis = UILayoutConstraintAxisVertical;
    textColumn.spacing = 4;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[textColumn, accessory]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.layoutMarginsRelativeArrangement = YES;
    row.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
    row.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12];
    row.layer.cornerRadius = 14;
    return row;
}

#pragma mark - Data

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

    BOOL enabled = _quotaSwitch.isOn;
    double quotaMB = [_quotaField.text doubleValue];
    BOOL triggered = [[stats objectForKey:@"quotaTriggered"] boolValue];

    if (!enabled || quotaMB <= 0) {
        _quotaStatusLabel.text = NSLocalizedString(@"Limit is off.", nil);
    } else {
        uint64_t limitBytes = (uint64_t)(quotaMB * (1ULL << 20));
        NSString *used = TSFormattedBytes(month);
        NSString *limit = TSFormattedBytes(limitBytes);
        if (triggered) {
            _quotaStatusLabel.text = [NSString stringWithFormat:NSLocalizedString(@"Used %@ of %@. Limit reached — cellular data was turned off. Turn it back on in Settings > Cellular.", nil), used, limit];
        } else if (month >= limitBytes) {
            _quotaStatusLabel.text = [NSString stringWithFormat:NSLocalizedString(@"Used %@ of %@. Over limit — cellular data will be turned off while the HUD is running.", nil), used, limit];
        } else {
            NSString *left = TSFormattedBytes(limitBytes - month);
            _quotaStatusLabel.text = [NSString stringWithFormat:NSLocalizedString(@"Used %@ of %@ · %@ left", nil), used, limit, left];
        }
    }
}

- (void)loadQuotaSettings
{
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:JBROOT_PATH_NSSTRING(USER_DEFAULTS_PATH)];
    _quotaSwitch.on = [[prefs objectForKey:HUDUserDefaultsKeyCellularQuotaEnabled] boolValue];
    double quotaMB = [[prefs objectForKey:HUDUserDefaultsKeyCellularQuotaMB] doubleValue];
    _quotaField.text = quotaMB > 0 ? [NSString stringWithFormat:@"%.0f", quotaMB] : @"";
}

- (void)saveQuotaSettings
{
    NSMutableDictionary *prefs = [[NSDictionary dictionaryWithContentsOfFile:JBROOT_PATH_NSSTRING(USER_DEFAULTS_PATH)] mutableCopy] ?: [NSMutableDictionary dictionary];
    [prefs setObject:@(_quotaSwitch.isOn) forKey:HUDUserDefaultsKeyCellularQuotaEnabled];
    double quotaMB = [_quotaField.text doubleValue];
    [prefs setObject:@(quotaMB) forKey:HUDUserDefaultsKeyCellularQuotaMB];
    [prefs writeToFile:JBROOT_PATH_NSSTRING(USER_DEFAULTS_PATH) atomically:YES];
    notify_post(NOTIFY_RELOAD_HUD);
}

#pragma mark - Actions

- (void)tapClose
{
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)dismissKeyboard
{
    [self.view endEditing:YES];
}

- (void)quotaSwitchChanged
{
    [self saveQuotaSettings];
    [self refreshStats];
}

- (void)tapSaveQuota
{
    [self dismissKeyboard];
    double quotaMB = [_quotaField.text doubleValue];
    if (_quotaSwitch.isOn && quotaMB <= 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Invalid Limit", nil) message:NSLocalizedString(@"Please enter a limit greater than 0 MB, or turn the limit off.", nil) preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self saveQuotaSettings];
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
        }
        [stats writeToFile:JBROOT_PATH_NSSTRING(STATS_PATH) atomically:YES];
        notify_post(NOTIFY_RELOAD_STATS);
        [strongSelf refreshStats];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end