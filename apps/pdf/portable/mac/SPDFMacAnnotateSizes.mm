// Tool sizes in proportion to the picture (SPDFMacAnnotatePaletteSupport.h, "Sizes"): the brushes', pencil's and
// erasers' size, the pen's and arrow's width and the shapes' outline are remembered as on a picture 1000 pixels on its
// long side and drawn on a larger picture or canvas in proportion, so a line keeps the same share of any picture
// instead of a 2 px pen vanishing on a 50 MP photo. On PDFs they stay points. The text box's size is a font size in
// points everywhere and stays as it is.
#import "SPDFMacAnnotatePaletteSupport.h"

static const double kReferenceSide = 1000, kMostScale = 16;

double SPDFAnnotateSizeScale(SPDFMacAnnotateSession* session) {
    spdf_paint_doc* doc = session && session.kind != SPDFAnnotateDocumentPDF ? session.canvas : NULL;
    int width = 0, height = 0;
    if (doc) spdf_paint_size(doc, &width, &height);
    return MIN(kMostScale, MAX(1.0, MAX(width, height) / kReferenceSide));
}

typedef NS_ENUM(NSInteger, SPDFSizeKind) { SPDFSizeNone, SPDFSizeSize, SPDFSizeWidth, SPDFSizeOutline };

static SPDFSizeKind SPDFSizeKindOf(NSString* tool) {
    if ([tool isEqual:@"pen"] || [tool isEqual:@"arrow"]) return SPDFSizeWidth;
    if ([tool isEqual:@"shape"]) return SPDFSizeOutline;
    if ([tool isEqual:@"pencil"] || [tool isEqual:@"eraser"] || SPDFAnnotateBrushIndex(tool) > 0) return SPDFSizeSize;
    return SPDFSizeNone;
}

static double SPDFStoredSize(NSString* tool, NSDictionary* o) {
    switch (SPDFSizeKindOf(tool)) {
        case SPDFSizeSize: return [o[@"size"] doubleValue];
        case SPDFSizeWidth: return [o[@"width"] doubleValue];
        case SPDFSizeOutline:
            return [o[@"outline"] isKindOfClass:[NSDictionary class]] ? [o[@"outline"][@"width"] doubleValue] : 0;
        case SPDFSizeNone: return 0;
    }
    return 0;
}

static double SPDFDrawnSize(double stored, double scale) {
    if (scale == 1) return stored;
    double size = stored * scale;
    return size < 10 ? round(size * 2) / 2 : round(size);  // as the palette shows it
}

double SPDFAnnotateToolSize(NSString* tool, double scale) {
    double stored = SPDFStoredSize(tool, SPDFAnnotateToolOptions(tool));
    return stored > 0 ? SPDFDrawnSize(stored, scale) : 0;
}

NSDictionary* SPDFAnnotateSizeOptions(NSString* tool, double size, double scale) {
    NSNumber* stored = @(scale == 1 ? size : size / scale);
    switch (SPDFSizeKindOf(tool)) {
        case SPDFSizeSize: return @{@"size" : stored};
        case SPDFSizeWidth: return @{@"width" : stored};
        case SPDFSizeOutline: return @{@"outline" : @{@"width" : stored}};
        case SPDFSizeNone: return @{};
    }
    return @{};
}

NSDictionary* SPDFAnnotateDrawnToolOptions(NSString* tool, double scale) {
    NSDictionary* options = SPDFAnnotateToolOptions(tool);
    double size = SPDFAnnotateToolSize(tool, scale);
    if (scale == 1 || size <= 0) return options;
    NSMutableDictionary* drawn = [options mutableCopy];
    NSDictionary* sized = SPDFAnnotateSizeOptions(tool, size, 1);
    for (NSString* key in sized) {
        if ([sized[key] isKindOfClass:[NSDictionary class]] && [drawn[key] isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary* nested = [drawn[key] mutableCopy];
            [nested addEntriesFromDictionary:sized[key]];
            drawn[key] = nested;
        } else {
            drawn[key] = sized[key];
        }
    }
    return drawn;
}

BOOL SPDFAnnotateSizeRange(NSString* tool, double scale, double* low, double* high) {
    SPDFSizeKind kind = SPDFSizeKindOf(tool);
    if (kind == SPDFSizeNone) return NO;
    BOOL pencil = [tool isEqual:@"pencil"], eraser = [tool isEqual:@"eraser"];
    *low = eraser ? 4 : kind == SPDFSizeWidth ? 0.5 : 1;  // the finest stays fine on any picture
    double most = pencil || kind == SPDFSizeWidth ? 20 : kind == SPDFSizeOutline ? 50 : 100;
    *high = round(most * scale);
    return YES;
}
