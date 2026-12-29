// On macOS: clang -fobjc-arc -framework Foundation TuistNetworkTests.m -o /tmp/network-tests && /tmp/network-tests
#import "TuistNetwork.m"

// Write a completion without sending the request over the network.
static void checkURL(NSString *input, BOOL full, NSString *expected) {
  NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:input]];
  TNRecorder *recorder = [[TNRecorder alloc] initWithRequest:request cachedResponse:nil client:nil];
  recorder.recordId = @"1";
  recorder.start = [NSDate date];
  recorder.full = full;
  [recorder finishWithError:nil];
  NSData *data = [NSData dataWithContentsOfFile:gLog];
  [[NSFileManager defaultManager] removeItemAtPath:gLog error:nil];
  NSDictionary *record = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  NSCAssert([record[@"url"] isEqual:expected], @"Expected %@, recorded %@", expected, record);
}

int main(void) {
  @autoreleasepool {
    gLog = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    gApp = @"test";
    checkURL(@"https://user:secret@example.com/path", NO, @"https://example.com/path");
    checkURL(@"https://user@example.com/path", NO, @"https://example.com/path");
    NSString *url = @"https://u:p%40ss@example.com:8443/@me?q=value&flag#token";
    checkURL(url, NO, @"https://example.com:8443/@me?q=*&flag");
    checkURL(url, YES, url);
  }
}
