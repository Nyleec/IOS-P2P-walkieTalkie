#import "ViewController.h"
#import "SessionManager.h"

@interface ViewController ()

@property (nonatomic, strong) SessionManager *manager;
@property (nonatomic, strong) UIButton *pttButton;
@property (nonatomic, strong) UITableView *tableView;

@end

@implementation ViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.manager = [[SessionManager alloc] init];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"WalkiePeer-ObjC";
    
    // Table view for peers
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    [self.view addSubview:self.tableView];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    
    // PTT button
    self.pttButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.pttButton.layer.cornerRadius = 60;
    self.pttButton.clipsToBounds = YES;
    [self.pttButton setTitle:@"PTT" forState:UIControlStateNormal];
    [self.pttButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.pttButton.backgroundColor = [UIColor systemBlueColor];
    [self.view addSubview:self.pttButton];
    self.pttButton.translatesAutoresizingMaskIntoConstraints = NO;
    
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.pttButton.topAnchor constant:-20],
        
        [self.pttButton.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.pttButton.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-40],
        [self.pttButton.widthAnchor constraintEqualToConstant:120],
        [self.pttButton.heightAnchor constraintEqualToConstant:120]
    ]];
    
    // Long-press style: use touch down/up
    [self.pttButton addTarget:self action:@selector(pttDown) forControlEvents:UIControlEventTouchDown];
    [self.pttButton addTarget:self action:@selector(pttUp) forControlEvents:UIControlEventTouchUpInside];
    [self.pttButton addTarget:self action:@selector(pttUp) forControlEvents:UIControlEventTouchUpOutside];
    [self.pttButton addTarget:self action:@selector(pttUp) forControlEvents:UIControlEventTouchCancel];
    
    // Observe changes to connected peers (simple polling refresh)
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weak refreshLoop];
    });
}

- (void)refreshLoop {
    [self.tableView reloadData];
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weak refreshLoop];
    });
}

- (void)pttDown {
    self.pttButton.backgroundColor = [UIColor systemRedColor];
    [self.manager startTransmission];
}

- (void)pttUp {
    self.pttButton.backgroundColor = [UIColor systemBlueColor];
    [self.manager stopTransmission];
}

#pragma mark - Table view datasource/delegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return self.manager.foundPeers.count;
    return self.manager.connectedPeers.count;
}
- (NSString*)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"Found Peers" : @"Connected Peers";
}
- (UITableViewCell*)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *ID = @"cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:ID];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:ID];
    MCPeerID *peer = indexPath.section == 0 ? self.manager.foundPeers[indexPath.row] : self.manager.connectedPeers[indexPath.row];
    cell.textLabel.text = peer.displayName;
    if (indexPath.section == 0) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.accessoryType = UITableViewCellAccessoryNone;
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        MCPeerID *peer = self.manager.foundPeers[indexPath.row];
        [self.manager invitePeer:peer];
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

@end
