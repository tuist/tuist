// libTuistNetwork: records the HTTP(S) requests an app on a cloud simulator makes.
//
// The server injects it into one simulator's apps through that simulator's own
// launchd environment (`launchctl setenv DYLD_INSERT_LIBRARIES` inside the
// device, see `Tuist.Sandboxes.Devices`), with `TUIST_NETWORK_DIR` naming the
// simulator's capture directory on the Mac. Nothing else on the Mac loads it.
//
// It records through an NSURLProtocol that replays each request on its own
// session, so TLS is never intercepted and no certificate is installed. It
// covers URLSession.shared and every session an app creates, except where the
// replay would change what the app sees: background sessions, sessions whose
// delegate answers authentication challenges (client certificates, certificate
// pinning), and streamed uploads pass through unrecorded.
//
// Each request appends JSON lines to `$TUIST_NETWORK_DIR/requests.jsonl`: one
// `"t":"s"` line when it starts, so the dashboard shows it pending, and one
// `"t":"e"` line with the whole record when it ends. Two files in the
// directory switch what it records, checked for every request: `paused` stops
// recording, and `full` keeps headers and bodies (bodies up to 1 MB each, in
// `bodies/<id>.req` and `bodies/<id>.res`). With
// `full` absent it keeps the method, the URL with its query values hidden, the
// status, the timing and the sizes. Authorization and cookie headers are always
// hidden.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <sys/mount.h>
#import <unistd.h>

static NSString *const kMark = @"dev.tuist.network.replay";
static const NSUInteger kMaxBody = 1024 * 1024;
// Bodies stop being kept while the Mac has less free disk than this, so a long
// session of downloads cannot fill it; metadata keeps being recorded.
static const unsigned long long kMinFreeBytes = 4ull * 1024 * 1024 * 1024;

static NSString *gDir;
static NSString *gLog;
static NSString *gApp;
static int gPid;
static volatile int64_t gCounter;

static BOOL flag(NSString *name) {
  return access([[gDir stringByAppendingPathComponent:name] fileSystemRepresentation], F_OK) == 0;
}

static BOOL roomForBodies(void) {
  struct statfs fs;
  return statfs(gDir.fileSystemRepresentation, &fs) == 0 && (unsigned long long)fs.f_bavail * fs.f_bsize > kMinFreeBytes;
}

static void writeLine(NSDictionary *record) {
  NSData *json = [NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
  if (!json) return;
  NSMutableData *line = [json mutableCopy];
  [line appendBytes:"\n" length:1];
  @synchronized([NSFileManager class]) {
    // O_APPEND keeps lines from several apps on one simulator whole.
    FILE *f = fopen(gLog.fileSystemRepresentation, "a");
    if (!f) return;
    fwrite(line.bytes, 1, line.length, f);
    fclose(f);
  }
}

static NSNumber *msSince1970(NSDate *date) { return @(llround(date.timeIntervalSince1970 * 1000.0)); }

static BOOL hiddenHeader(NSString *name) {
  NSString *n = name.lowercaseString;
  return [n isEqual:@"authorization"] || [n isEqual:@"proxy-authorization"] || [n isEqual:@"cookie"] ||
         [n isEqual:@"set-cookie"];
}

static NSArray *headerPairs(NSDictionary *headers) {
  NSMutableArray *pairs = [NSMutableArray array];
  for (NSString *name in [headers.allKeys sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]) {
    NSString *value = [headers[name] description];
    [pairs addObject:@[ name, hiddenHeader(name) ? @"[hidden]" : value ]];
  }
  return pairs;
}

// The URL with each query value replaced by `*`, keys kept, and no fragment,
// which can hold a token, such as an OAuth redirect's.
static NSString *withoutQueryValues(NSURL *url) {
  NSURLComponents *c = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
  c.fragment = nil;
  if (!c.percentEncodedQuery.length) return c.URL.absoluteString ?: url.absoluteString;
  NSMutableArray *items = [NSMutableArray array];
  for (NSString *part in [c.percentEncodedQuery componentsSeparatedByString:@"&"]) {
    NSRange eq = [part rangeOfString:@"="];
    [items addObject:eq.location == NSNotFound ? part : [[part substringToIndex:eq.location] stringByAppendingString:@"=*"]];
  }
  c.percentEncodedQuery = [items componentsJoinedByString:@"&"];
  return c.URL.absoluteString ?: url.absoluteString;
}

// Keeps a body as `bodies/<id>.<kind>` beside the log, at most 1 MB of it.
static NSDictionary *body(NSString *recordId, NSString *kind, NSData *data, NSUInteger size, NSString *mime) {
  NSData *kept = data.length > kMaxBody ? [data subdataWithRange:NSMakeRange(0, kMaxBody)] : data;
  NSString *dir = [gDir stringByAppendingPathComponent:@"bodies"];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *name = [NSString stringWithFormat:@"%@.%@", recordId, kind];
  if (![kept writeToFile:[dir stringByAppendingPathComponent:name] atomically:NO]) return nil;
  NSMutableDictionary *b = [@{@"size" : @(size), @"kept" : @(kept.length)} mutableCopy];
  if (mime) b[@"mime"] = mime;
  return b;
}

static NSNumber *span(NSDate *start, NSDate *end) {
  if (!start || !end) return @(-1);
  return @(MAX(0, llround([end timeIntervalSinceDate:start] * 1000.0)));
}

@interface TNRecorder : NSURLProtocol
@property(nonatomic, strong) NSURLSessionDataTask *replay;
@property(nonatomic, copy) NSString *recordId;
@property(nonatomic) BOOL full;
@property(nonatomic, strong) NSDate *start;
@property(nonatomic, strong) NSData *requestBody;
@property(nonatomic, strong) NSHTTPURLResponse *response;
@property(nonatomic, strong) NSMutableData *responseBody;
@property(nonatomic) NSUInteger responseBytes;
@property(nonatomic, strong) NSURLSessionTaskMetrics *metrics;
@property(nonatomic) BOOL redirected;
@property(nonatomic) BOOL stopped;
@end

@interface TNReplayDelegate : NSObject <NSURLSessionDataDelegate>
@end

static NSMapTable *gReplays;

static NSURLSession *replaySession(void) {
  static NSURLSession *session;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    gReplays = [NSMapTable strongToWeakObjectsMapTable];
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.protocolClasses = @[];
    config.URLCache = nil;
    session = [NSURLSession sessionWithConfiguration:config delegate:[TNReplayDelegate new] delegateQueue:nil];
  });
  return session;
}

static TNRecorder *recorderFor(NSURLSessionTask *task) {
  @synchronized(gReplays) {
    return [gReplays objectForKey:task];
  }
}

@implementation TNRecorder

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
  NSString *scheme = request.URL.scheme.lowercaseString;
  if (!([scheme isEqual:@"http"] || [scheme isEqual:@"https"])) return NO;
  if ([NSURLProtocol propertyForKey:kMark inRequest:request]) return NO;
  return !flag(@"paused");
}

+ (BOOL)canInitWithTask:(NSURLSessionTask *)task {
  // A streamed upload asks its delegate for the body again on a redirect,
  // which the replay cannot do.
  if ([task isKindOfClass:[NSURLSessionUploadTask class]] && task.originalRequest.HTTPBodyStream) return NO;
  return [self canInitWithRequest:task.currentRequest ?: task.originalRequest];
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
  return request;
}

- (void)startLoading {
  NSMutableURLRequest *request = [self.request mutableCopy];
  [NSURLProtocol setProperty:@YES forKey:kMark inRequest:request];
  self.full = flag(@"full") && roomForBodies();
  if (self.full) {
    NSData *data = request.HTTPBody;
    if (!data && request.HTTPBodyStream) {
      NSMutableData *read = [NSMutableData data];
      NSInputStream *stream = request.HTTPBodyStream;
      [stream open];
      uint8_t buffer[16384];
      NSInteger n;
      while ((n = [stream read:buffer maxLength:sizeof(buffer)]) > 0) [read appendBytes:buffer length:(NSUInteger)n];
      [stream close];
      request.HTTPBodyStream = nil;
      request.HTTPBody = read;
      data = read;
    }
    self.requestBody = data;
    self.responseBody = [NSMutableData data];
  }
  self.recordId = [NSString stringWithFormat:@"%d-%lld", gPid, (long long)__atomic_add_fetch(&gCounter, 1, __ATOMIC_RELAXED)];
  self.start = [NSDate date];
  writeLine(@{
    @"t" : @"s",
    @"id" : self.recordId,
    @"app" : gApp,
    @"method" : self.request.HTTPMethod ?: @"GET",
    @"url" : self.full ? self.request.URL.absoluteString : withoutQueryValues(self.request.URL),
    @"started_at" : msSince1970(self.start)
  });
  self.replay = [replaySession() dataTaskWithRequest:request];
  @synchronized(gReplays) {
    [gReplays setObject:self forKey:self.replay];
  }
  [self.replay resume];
}

- (void)stopLoading {
  self.stopped = YES;
  [self.replay cancel];
}

- (void)finishWithError:(NSError *)error {
  NSHTTPURLResponse *response = self.response;
  NSString *mime = response.MIMEType;
  NSMutableDictionary *record = [@{
    @"t" : @"e",
    @"id" : self.recordId,
    @"app" : gApp,
    @"method" : self.request.HTTPMethod ?: @"GET",
    @"url" : self.full ? self.request.URL.absoluteString : withoutQueryValues(self.request.URL),
    @"started_at" : msSince1970(self.start),
    @"duration_ms" : span(self.start, [NSDate date]),
    @"status" : @(response.statusCode),
    @"request_bytes" : @(self.requestBody.length ?: self.request.HTTPBody.length),
    @"response_bytes" : @(self.responseBytes),
    @"full" : @(self.full)
  } mutableCopy];
  if (mime) record[@"mime"] = mime;
  if (error) record[@"error"] = error.localizedDescription ?: @"Failed";

  NSURLSessionTaskTransactionMetrics *m = self.metrics.transactionMetrics.lastObject;
  if (m) {
    record[@"timing"] = @{
      @"dns" : span(m.domainLookupStartDate, m.domainLookupEndDate),
      @"connect" : span(m.connectStartDate, m.secureConnectionStartDate ?: m.connectEndDate),
      @"tls" : span(m.secureConnectionStartDate, m.secureConnectionEndDate),
      @"send" : span(m.requestStartDate, m.requestEndDate),
      @"wait" : span(m.requestEndDate, m.responseStartDate),
      @"receive" : span(m.responseStartDate, m.responseEndDate)
    };
    if (m.networkProtocolName) record[@"protocol"] = m.networkProtocolName;
  }

  if (self.full) {
    record[@"request_headers"] = headerPairs(self.request.allHTTPHeaderFields ?: @{});
    if (response) record[@"response_headers"] = headerPairs(response.allHeaderFields);
    NSString *requestMime = [self.request valueForHTTPHeaderField:@"Content-Type"];
    NSDictionary *requestBody = self.requestBody.length ? body(self.recordId, @"req", self.requestBody, self.requestBody.length, requestMime) : nil;
    NSDictionary *responseBody = self.responseBytes ? body(self.recordId, @"res", self.responseBody, self.responseBytes, mime) : nil;
    if (requestBody) record[@"request_body"] = requestBody;
    if (responseBody) record[@"response_body"] = responseBody;
  }
  writeLine(record);
}

@end

@implementation TNReplayDelegate

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completionHandler {
  // The app's own loading system follows the redirect with a new request,
  // which is recorded on its own.
  TNRecorder *p = recorderFor(task);
  NSMutableURLRequest *next = [request mutableCopy];
  [NSURLProtocol removePropertyForKey:kMark inRequest:next];
  p.response = response;
  p.redirected = YES;
  // The loading system lets go of this protocol once it has the new
  // request, so the redirect is recorded now.
  [p finishWithError:nil];
  [p.client URLProtocol:p wasRedirectedToRequest:next redirectResponse:response];
  completionHandler(nil);
  [task cancel];
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)task
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
  TNRecorder *p = recorderFor(task);
  if (p.redirected) return completionHandler(NSURLSessionResponseCancel);
  p.response = (NSHTTPURLResponse *)response;
  [p.client URLProtocol:p didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
  completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
  TNRecorder *p = recorderFor(task);
  if (p.redirected) return;
  p.responseBytes += data.length;
  if (p.responseBody && p.responseBody.length < kMaxBody) {
    [p.responseBody appendData:data.length > kMaxBody - p.responseBody.length
                                   ? [data subdataWithRange:NSMakeRange(0, kMaxBody - p.responseBody.length)]
                                   : data];
  }
  [p.client URLProtocol:p didLoadData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics {
  recorderFor(task).metrics = metrics;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
  TNRecorder *p = recorderFor(task);
  if (!p) return;
  // A redirect ended the replay and handed the app the new request, which
  // is recorded on its own.
  if (!p.redirected) [p finishWithError:error];
  if (!p.redirected && !p.stopped) {
    if (error) [p.client URLProtocol:p didFailWithError:error];
    else [p.client URLProtocolDidFinishLoading:p];
  }
  @synchronized(gReplays) {
    [gReplays removeObjectForKey:task];
  }
}

@end

// Sessions an app creates get the recorder first in their protocols, unless the
// replay would hide something from their delegate.
static BOOL answersChallenges(id delegate) {
  return [delegate respondsToSelector:@selector(URLSession:didReceiveChallenge:completionHandler:)] ||
         [delegate respondsToSelector:@selector(URLSession:task:didReceiveChallenge:completionHandler:)];
}

static NSURLSessionConfiguration *withRecorder(NSURLSessionConfiguration *config, id delegate) {
  if (!config || config.identifier || answersChallenges(delegate)) return config;
  if ([config.protocolClasses containsObject:[TNRecorder class]]) return config;
  NSURLSessionConfiguration *copy = [config copy];
  copy.protocolClasses = [@[ [TNRecorder class] ] arrayByAddingObjectsFromArray:config.protocolClasses ?: @[]];
  return copy;
}

static NSURLSession *(*originalSessionWithConfiguration)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *);

static NSURLSession *sessionWithConfiguration(id self, SEL _cmd, NSURLSessionConfiguration *config, id delegate, NSOperationQueue *queue) {
  return originalSessionWithConfiguration(self, _cmd, withRecorder(config, delegate), delegate, queue);
}

__attribute__((constructor)) static void install(void) {
  @autoreleasepool {
    // Only installed apps: the simulator's daemons inherit the same
    // environment and are left alone.
    NSString *path = NSBundle.mainBundle.bundlePath;
    if (![path containsString:@"/data/Containers/Bundle/Application/"]) return;
    const char *dir = getenv("TUIST_NETWORK_DIR");
    if (!dir || !*dir) return;
    gDir = [NSString stringWithUTF8String:dir];
    gLog = [gDir stringByAppendingPathComponent:@"requests.jsonl"];
    gApp = NSBundle.mainBundle.bundleIdentifier ?: path.lastPathComponent;
    gPid = getpid();
    // The app's children (extensions it spawns) are not apps of their own.
    unsetenv("DYLD_INSERT_LIBRARIES");

    Method m = class_getClassMethod([NSURLSession class], @selector(sessionWithConfiguration:delegate:delegateQueue:));
    originalSessionWithConfiguration = (void *)method_setImplementation(m, (IMP)sessionWithConfiguration);
    // URLSession.shared and NSURLConnection.
    [NSURLProtocol registerClass:[TNRecorder class]];
  }
}
