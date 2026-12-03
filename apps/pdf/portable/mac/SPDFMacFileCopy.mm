#import "SPDFMacFileCopy.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// The file's bytes, read when another app pastes them rather than when they are copied: a large PDF costs nothing
// until something asks for it.
@interface SPDFFileCopyContents : NSObject <NSPasteboardItemDataProvider>
@property(nonatomic, copy) NSString* path;
@end

@implementation SPDFFileCopyContents
- (void)pasteboard:(NSPasteboard*)pasteboard item:(NSPasteboardItem*)item provideDataForType:(NSPasteboardType)type {
    (void)pasteboard;
    NSData* data = [NSData dataWithContentsOfFile:self.path options:NSDataReadingMappedIfSafe error:nil];
    if (data) [item setData:data forType:type];
}
@end

// The data type a file's own bytes are pasted as: PDF, or a picture format other apps read directly.
static NSPasteboardType ContentsType(NSString* path) {
    UTType* type = [UTType typeWithFilenameExtension:path.pathExtension.lowercaseString];
    if (!type) return nil;
    if ([type conformsToType:UTTypePDF]) return NSPasteboardTypePDF;
    for (UTType* picture in @[ UTTypePNG, UTTypeJPEG, UTTypeTIFF, UTTypeHEIC, UTTypeGIF ])
        if ([type conformsToType:picture]) return picture.identifier;
    return nil;
}

BOOL SPDFWriteFilesToPasteboard(NSArray<NSString*>* paths, NSPasteboard* pasteboard) {
    NSMutableArray<NSPasteboardItem*>* items = [NSMutableArray array];
    for (NSString* path in paths) {
        NSNumber* regular = nil;
        NSURL* url = path.length ? [NSURL fileURLWithPath:path] : nil;
        if (!url || ![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue)
            return NO;
        NSPasteboardItem* item = [NSPasteboardItem new];
        [item setString:url.absoluteString forType:NSPasteboardTypeFileURL];
        [item setString:path.lastPathComponent forType:NSPasteboardTypeString];
        // A quit hands over promised bytes before the app goes, so a very large file goes as its file URL alone.
        NSNumber* size = nil;
        [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        NSPasteboardType contents = paths.count == 1 && size.unsignedLongLongValue <= 64ull << 20 ? ContentsType(path) : nil;
        if (contents) {
            SPDFFileCopyContents* provider = [SPDFFileCopyContents new];
            provider.path = path;
            [item setDataProvider:provider forTypes:@[ contents ]];
        }
        [items addObject:item];
    }
    if (!items.count) return NO;
    [pasteboard clearContents];
    return [pasteboard writeObjects:items];
}
