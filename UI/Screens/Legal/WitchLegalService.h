#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WitchLegalDocumentKind) {
    WitchLegalDocumentPrivacy = 0,
    WitchLegalDocumentTerms = 1,
};

@interface WitchLegalService : NSObject

@property (class, nonatomic, readonly) WitchLegalService *shared;

@property (class, nonatomic, readonly) NSString *privacyWebURLString;
@property (class, nonatomic, readonly) NSString *termsWebURLString;

@property (nonatomic, readonly) BOOL accepted;

- (void)markAccepted;

// Starts the privacy/terms download in the background for first-run users.
- (void)prefetchIfNeeded;

// Network first, then the on-disk cache, then the copy bundled in the app.
// Completion is always called on the main queue.
- (void)loadDocumentsWithCompletion:(nullable void (^)(void))completion;

- (NSString *)markdownForDocument:(WitchLegalDocumentKind)kind;
- (BOOL)isOfflineCopyForDocument:(WitchLegalDocumentKind)kind;

@end

NS_ASSUME_NONNULL_END
