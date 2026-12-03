#pragma once
#import <Cocoa/Cocoa.h>

// Files on the clipboard the way Finder puts them there: one item per file with its file URL and its name as plain
// text (older readers get NSFilenamesPboardType from the file URLs). With one file, a PDF's data and a picture's data
// ride along too, read only when an app pastes them, so Preview and editors that take PDF or image data get them.
// Pasting then works in Finder (a copy of the file), Mail, Messages, WeChat, Slack and so on. NO when a path is not a
// regular file on this Mac (nothing is written then).
BOOL SPDFWriteFilesToPasteboard(NSArray<NSString*>* paths, NSPasteboard* pasteboard);
