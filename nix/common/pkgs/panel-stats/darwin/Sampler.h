#import <Foundation/Foundation.h>

NSDictionary *ReadUsage(BOOL network);
NSMutableDictionary *ReadTotals(BOOL disk, BOOL gpu);
NSMutableDictionary *ReadDetails(BOOL cpu, BOOL disk, BOOL gpu, BOOL processes, NSString *page);
BOOL SameUserProcess(pid_t pid, uint64_t start);
