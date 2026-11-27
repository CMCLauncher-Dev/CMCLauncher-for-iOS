#import "PLAccountsViewController.h"
#import "PLTheme.h"
#import "PLCore.h"
#import "LauncherPreferences.h"
#import "authenticator/BaseAuthenticator.h"

@interface PLAccountCell : UITableViewCell
@property(nonatomic) UIView *card;
@property(nonatomic) UIView *avatar;
@property(nonatomic) UILabel *initial;
@property(nonatomic) UILabel *nameLabel;
@property(nonatomic) UILabel *kindLabel;
@property(nonatomic) UIImageView *check;
- (void)applyName:(NSString *)name kind:(NSString *)kind selected:(BOOL)selected;
@end

@implementation PLAccountCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.contentView.backgroundColor = UIColor.clearColor;
    _card = [UIView new];
    _card.translatesAutoresizingMaskIntoConstraints = NO;
    [PLTheme applyCardStyle:_card];
    [self.contentView addSubview:_card];
    _avatar = [UIView new];
    _avatar.translatesAutoresizingMaskIntoConstraints = NO;
    _avatar.backgroundColor = [PLTheme accentSoft];
    _avatar.layer.cornerRadius = 23;
    _avatar.layer.cornerCurve = kCACornerCurveContinuous;
    [_card addSubview:_avatar];
    _initial = [UILabel new];
    _initial.translatesAutoresizingMaskIntoConstraints = NO;
    _initial.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
    _initial.textColor = [PLTheme accent];
    _initial.textAlignment = NSTextAlignmentCenter;
    [_avatar addSubview:_initial];
    _nameLabel = [UILabel new];
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel.font = [PLTheme headlineFont];
    _nameLabel.textColor = [PLTheme primaryText];
    [_card addSubview:_nameLabel];
    _kindLabel = [UILabel new];
    _kindLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _kindLabel.font = [PLTheme captionFont];
    _kindLabel.textColor = [PLTheme secondaryText];
    [_card addSubview:_kindLabel];
    _check = [[UIImageView alloc] initWithImage:[PLTheme symbol:@"checkmark.circle.fill" pointSize:22]];
    _check.translatesAutoresizingMaskIntoConstraints = NO;
    _check.tintColor = [PLTheme accent];
    [_card addSubview:_check];
    [NSLayoutConstraint activateConstraints:@[
        [_card.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
        [_card.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
        [_card.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:[PLTheme gutter]],
        [_card.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-[PLTheme gutter]],
        [_avatar.leadingAnchor constraintEqualToAnchor:_card.leadingAnchor constant:14],
        [_avatar.centerYAnchor constraintEqualToAnchor:_card.centerYAnchor],
        [_avatar.widthAnchor constraintEqualToConstant:46],
        [_avatar.heightAnchor constraintEqualToConstant:46],
        [_initial.centerXAnchor constraintEqualToAnchor:_avatar.centerXAnchor],
        [_initial.centerYAnchor constraintEqualToAnchor:_avatar.centerYAnchor],
        [_nameLabel.leadingAnchor constraintEqualToAnchor:_avatar.trailingAnchor constant:13],
        [_nameLabel.topAnchor constraintEqualToAnchor:_card.topAnchor constant:15],
        [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_check.leadingAnchor constant:-10],
        [_kindLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
        [_kindLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:3],
        [_kindLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_check.leadingAnchor constant:-8],
        [_check.trailingAnchor constraintEqualToAnchor:_card.trailingAnchor constant:-16],
        [_check.centerYAnchor constraintEqualToAnchor:_card.centerYAnchor],
        [_check.widthAnchor constraintEqualToConstant:22],
        [_check.heightAnchor constraintEqualToConstant:22]
    ]];
    return self;
}

- (void)applyName:(NSString *)name kind:(NSString *)kind selected:(BOOL)selected {
    self.nameLabel.text = name;
    self.initial.text = name.length ? [[name substringToIndex:1] uppercaseString] : @"?";
    self.kindLabel.text = kind;
    self.check.hidden = !selected;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
    [super setHighlighted:highlighted animated:animated];
    [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.card.transform = highlighted ? CGAffineTransformMakeScale(0.975, 0.975) : CGAffineTransformIdentity;
    } completion:nil];
}

@end

@interface PLAccountsViewController ()
@property(nonatomic) UITableView *tableView;
@property(nonatomic) NSArray<NSString *> *accounts;
@property(nonatomic) NSString *selectedName;
@property(nonatomic) MicrosoftAuthenticator *pendingMicrosoft;
@property(nonatomic) BaseAuthenticator *previousAccount;
@property(nonatomic) UIAlertController *loginAlert;
@property(nonatomic) BOOL authenticationBusy;
@end

@implementation PLAccountsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [PLTheme canvas];
    self.navigationItem.title = @"Accounts";
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.showsVerticalScrollIndicator = NO;
    [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[PLTheme symbol:@"plus" pointSize:17 weight:UIFontWeightBold] style:UIBarButtonItemStylePlain target:self action:@selector(addAccount)];
    [self reloadAccounts];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadAccounts];
}

- (void)reloadAccounts {
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:[[plc_home_dir() stringByAppendingPathComponent:@"accounts"] stringByStandardizingPath] error:nil];
    NSMutableArray *names = [NSMutableArray new];
    for (NSString *file in files) if ([file.pathExtension isEqualToString:@"json"]) [names addObject:file.stringByDeletingPathExtension];
    self.accounts = [names sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    self.selectedName = getPrefObject(@"internal.selected_account") ?: @"";
    [self.tableView reloadData];
    if (!self.accounts.count) {
        UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 300, 180)];
        hint.numberOfLines = 0;
        hint.textAlignment = NSTextAlignmentCenter;
        hint.font = [PLTheme bodyFont];
        hint.textColor = [PLTheme secondaryText];
        hint.text = @"No accounts\nTap + to add one";
        self.tableView.backgroundView = hint;
    } else self.tableView.backgroundView = nil;
}

- (void)addAccount {
    if (self.authenticationBusy) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Add account" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak PLAccountsViewController *weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Microsoft account" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [weakSelf startMicrosoftLogin]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Offline account" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [weakSelf promptOfflineName]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)startMicrosoftLogin {
    if (self.authenticationBusy) return;
    self.authenticationBusy = YES;
    self.previousAccount = BaseAuthenticator.current;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    self.tableView.userInteractionEnabled = NO;
    MicrosoftAuthenticator *auth = [[MicrosoftAuthenticator alloc] initWithData:[NSMutableDictionary new]];
    self.pendingMicrosoft = auth;
    __weak PLAccountsViewController *weakSelf = self;
    [auth loginWithCallback:^(id status, BOOL success) {
        PLAccountsViewController *owner = weakSelf;
        if (!owner || owner.pendingMicrosoft != auth) return;
        if (!success) {
            [owner finishMicrosoftLogin:status];
            return;
        }
        if ([status isKindOfClass:NSDictionary.class]) {
            [owner showMicrosoftCode:status[@"userCode"] url:status[@"verificationURL"]];
        } else if (status == nil) {
            setPrefObject(@"internal.selected_account", auth.authData[@"username"]);
            BaseAuthenticator.current = auth;
            [owner finishMicrosoftLogin:nil];
        } else if ([status isKindOfClass:NSString.class] && ![status isEqualToString:@"DEMO"]) {
            owner.loginAlert.message = status;
        }
    }];
}

- (void)showMicrosoftCode:(NSString *)code url:(NSURL *)url {
    UIPasteboard.generalPasteboard.string = code;
    NSString *message = [NSString stringWithFormat:@"Open the Microsoft link, use your copied code, and return here after authorizing cmclauncher.\n\nCode: %@", code];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Microsoft sign-in" message:message preferredStyle:UIAlertControllerStyleAlert];
    self.loginAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Open Microsoft" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil]; }]];
    __weak PLAccountsViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        MicrosoftAuthenticator *pending = weakSelf.pendingMicrosoft;
        [pending cancelLogin];
        [weakSelf finishMicrosoftLogin:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
    }]];
    if (self.presentedViewController) {
        [self.presentedViewController dismissViewControllerAnimated:YES completion:^{ if (weakSelf.pendingMicrosoft) [weakSelf presentViewController:alert animated:YES completion:nil]; }];
    } else {
        [self presentViewController:alert animated:YES completion:nil];
    }
}

- (void)finishMicrosoftLogin:(id)error {
    if (!self.authenticationBusy) return;
    BOOL failed = error != nil;
    if (failed) BaseAuthenticator.current = self.previousAccount;
    self.authenticationBusy = NO;
    self.pendingMicrosoft = nil;
    self.previousAccount = nil;
    self.navigationItem.rightBarButtonItem.enabled = YES;
    self.tableView.userInteractionEnabled = YES;
    UIAlertController *login = self.loginAlert;
    self.loginAlert = nil;
    __weak PLAccountsViewController *weakSelf = self;
    void (^after)(void) = ^{
        if (!weakSelf) return;
        [weakSelf reloadAccounts];
        if (!failed || ([error isKindOfClass:NSError.class] && [error code] == NSURLErrorCancelled)) return;
        NSString *message = [error isKindOfClass:NSError.class] ? [error localizedDescription] : [error description];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Sign-in failed" message:message ?: @"Please try again." preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [weakSelf presentViewController:alert animated:YES completion:nil];
    };
    if (login.presentingViewController) [login dismissViewControllerAnimated:YES completion:after];
    else if (self.presentedViewController) [self.presentedViewController dismissViewControllerAnimated:YES completion:after];
    else after();
}

- (void)promptOfflineName {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Offline account" message:@"Enter a username" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"Steve";
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak PLAccountsViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Add" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *name = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!name.length) return;
        LocalAuthenticator *auth = [[LocalAuthenticator alloc] initWithInput:name];
        [auth loginWithCallback:^(id status, BOOL success) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (success && [auth saveChanges]) {
                    BaseAuthenticator.current = auth;
                    setPrefObject(@"internal.selected_account", auth.authData[@"username"]);
                    [weakSelf reloadAccounts];
                }
            });
        }];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.accounts.count; }
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath { return 78.0; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *identifier = @"CMCAccountCell";
    PLAccountCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) cell = [[PLAccountCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    NSString *name = self.accounts[indexPath.row];
    MicrosoftAuthenticator *account = [BaseAuthenticator loadSavedName:name];
    NSString *kind = account ? (account.authData[@"xboxGamertag"] ? @"Microsoft account" : @"Offline account") : @"Account";
    if ([name hasPrefix:@"Demo."]) kind = @"Microsoft account · Demo profile";
    [cell applyName:name kind:kind selected:[name isEqualToString:self.selectedName]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *name = self.accounts[indexPath.row];
    BaseAuthenticator *account = [BaseAuthenticator loadSavedName:name];
    if (!account) return;
    BaseAuthenticator.current = account;
    setPrefObject(@"internal.selected_account", name);
    self.selectedName = name;
    [tableView reloadData];
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (style != UITableViewCellEditingStyleDelete) return;
    NSString *name = self.accounts[indexPath.row];
    BaseAuthenticator *account = [BaseAuthenticator loadSavedName:name];
    if ([account isKindOfClass:MicrosoftAuthenticator.class]) [MicrosoftAuthenticator clearTokenDataOfProfile:account.authData[@"xuid"]];
    NSString *file = [[[plc_home_dir() stringByAppendingPathComponent:@"accounts"] stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"json"]] stringByStandardizingPath];
    [NSFileManager.defaultManager removeItemAtPath:file error:nil];
    if ([self.selectedName isEqualToString:name]) {
        BaseAuthenticator.current = nil;
        setPrefObject(@"internal.selected_account", @"");
        self.selectedName = @"";
    }
    [self reloadAccounts];
}

- (void)dealloc {
    [self.pendingMicrosoft cancelLogin];
    if (self.authenticationBusy) BaseAuthenticator.current = self.previousAccount;
}

@end