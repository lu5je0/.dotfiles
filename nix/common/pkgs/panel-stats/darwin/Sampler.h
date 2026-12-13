#import <Foundation/Foundation.h>

NSDictionary *ReadUsage(BOOL cpu, BOOL memory, BOOL network);
NSMutableDictionary *ReadDetails(BOOL disk, BOOL gpu, BOOL processes);
BOOL SameUserProcess(pid_t pid, uint64_t start);
