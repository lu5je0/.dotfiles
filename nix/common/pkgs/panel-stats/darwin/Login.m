#import "Login.h"

BOOL LaunchAtLogin(void) {
    return ![NSUserDefaults.standardUserDefaults boolForKey:@"DisableLaunchAtLogin"];
}

BOOL SetLaunchAtLogin(BOOL enabled, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *app = NSBundle.mainBundle.bundlePath;
    NSString *label = NSBundle.mainBundle.bundleIdentifier;
    NSURL *dir = [files.homeDirectoryForCurrentUser URLByAppendingPathComponent:@"Library/LaunchAgents"];
    NSURL *plist = [dir URLByAppendingPathComponent:[label stringByAppendingString:@".plist"]];

    // nix-darwin 提供系统入口。用户 profile 安装的独立应用才需要自己的登录项。
    BOOL managed = [files fileExistsAtPath:@"/Library/LaunchAgents/org.nixos.panel-stats.plist"];
    BOOL installed = [app hasPrefix:@"/Applications/"] ||
        [app hasPrefix:[NSHomeDirectory() stringByAppendingString:@"/Applications/"]];
    NSDictionary *existing = [NSDictionary dictionaryWithContentsOfURL:plist error:nil];
    if (!managed && enabled && installed) {
        NSDictionary *agent = @{
            @"Label": label, @"RunAtLoad": @YES, @"LimitLoadToSessionType": @"Aqua",
            @"ProgramArguments": @[NSBundle.mainBundle.executablePath, @"--login"],
        };
        if (![agent isEqual:existing] &&
            (![files createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:error] ||
             ![agent writeToURL:plist error:error]))
            return NO;
    } else if ((managed || !enabled) && [existing[@"Label"] isEqual:label]) {
        if (![files removeItemAtURL:plist error:error])
            return NO;
    }
    if (enabled != LaunchAtLogin())
        [NSUserDefaults.standardUserDefaults setBool:!enabled forKey:@"DisableLaunchAtLogin"];
    return YES;
}
