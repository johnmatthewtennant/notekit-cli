// notekit.m — compilation hub
// Originally scaffolded by generate-notes-cli.py — now maintained manually

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <CoreData/CoreData.h>
#include <mach-o/dyld.h>
#include <fcntl.h>

#include "disclaim.h"
#include "notekit-version-check.m"
// Explicit links support app-specific URL schemes. Block script, inline
// document, and local file links in Markdown and link attributes.
static BOOL isAllowedLinkScheme(NSURL *url) {
    NSString *scheme = [url.scheme lowercaseString];
    return scheme.length > 0 && ![scheme isEqualToString:@"javascript"] &&
        ![scheme isEqualToString:@"vbscript"] && ![scheme isEqualToString:@"data"] &&
        ![scheme isEqualToString:@"file"];
}

#include "notekit-generated.m"
#include "notekit-handwritten.m"
#include "notekit-tests.m"

// --- Main ---

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { usage(); return 1; }

        NSString *command = [NSString stringWithUTF8String:argv[1]];

        // Handle --help as first argument (before parsing other flags)
        if ([command isEqualToString:@"--help"] || [command isEqualToString:@"-h"]) { usage(); return 0; }
        if ([command isEqualToString:@"--version"]) { return cmdVersion(YES); }

        // Parse arguments
        NSMutableArray *positional = [NSMutableArray array];
        NSMutableDictionary *opts = [NSMutableDictionary dictionary];

        for (int i = 2; i < argc; i++) {
            NSString *arg = [NSString stringWithUTF8String:argv[i]];
            if ([arg isEqualToString:@"-h"]) {
                opts[@"help"] = @"true";
            } else if ([arg hasPrefix:@"--"]) {
                NSString *flag = [arg substringFromIndex:2];
                if ([flag isEqualToString:@"view"] &&
                    (i + 1 >= argc || ![@[@"small", @"large"] containsObject:[NSString stringWithUTF8String:argv[i + 1]]]))
                    errorExit(@"--view must be small or large");
                if ([flag isEqualToString:@"help"] ||
                    [flag isEqualToString:@"claude"] ||
                    [flag isEqualToString:@"agents"] ||
                    [flag isEqualToString:@"force"] ||
                    [flag isEqualToString:@"body-offset"] ||
                    [flag isEqualToString:@"dry-run"] ||
                    [flag isEqualToString:@"backup"] ||
                    [flag isEqualToString:@"diff"] ||
                    [flag isEqualToString:@"allow-empty"] ||
                    [flag isEqualToString:@"exact"] ||
                    [flag isEqualToString:@"case-insensitive"] ||
                    [flag isEqualToString:@"preserve-round-trip"] ||
                    [flag isEqualToString:@"metadata-json"] ||
                    [flag isEqualToString:@"keep-conflict"]) {
                    opts[flag] = @"true";
                } else if (i + 1 < argc) {
                    opts[flag] = [NSString stringWithUTF8String:argv[++i]];
                }
            } else {
                [positional addObject:arg];
            }
        }

        // Handle --help before loading frameworks
        if ([opts[@"help"] isEqualToString:@"true"]) { usage(); return 0; }
        if ([command isEqualToString:@"version"]) {
            return cmdVersion([opts[@"skip-check"] isEqualToString:@"true"]);
        }

        // Validate command name before loading frameworks
        NSSet *knownCommands = [NSSet setWithObjects:
            @"folders", @"list", @"get", @"read", @"read-attrs", @"read-structured",
            @"read-markdown", @"write-markdown", @"set-attr", @"move", @"search",
            @"pin", @"unpin", @"duplicate", @"create-folder", @"delete-folder",
            @"create-empty", @"create", @"create-markdown", @"delete", @"append", @"insert",
            @"delete-range", @"search-offset", @"replace", @"delete-line", @"insert-image", @"delete-attachment",
            @"get-link", @"add-link", @"add-note-link",
            @"export", @"import", @"sync", @"sync-daemon", @"sync-resolve-conflict", @"install-skill", @"version", @"test", nil];
        if (![knownCommands containsObject:command]) {
            fprintf(stderr, "Unknown command: %s\n", [command UTF8String]);
            usage();
            return 1;
        }

        attemptBackgroundUpgrade();

        // Reject unexpected positional arguments before loading frameworks
        if (positional.count > 0 &&
            ![command isEqualToString:@"folders"] &&
            ![command isEqualToString:@"install-skill"] &&
            ![command isEqualToString:@"test"]) {
            fprintf(stderr, "Error: unexpected argument '%s'. All arguments must use --flag syntax.\n", [positional[0] UTF8String]);
            usage();
            return 1;
        }

        // Handle commands that don't need Notes/CoreData access
        if ([command isEqualToString:@"install-skill"]) {
            BOOL wantClaude = [opts[@"claude"] isEqualToString:@"true"];
            BOOL wantAgents = [opts[@"agents"] isEqualToString:@"true"];
            BOOL force = [opts[@"force"] isEqualToString:@"true"];
            // Default: install to both
            if (!wantClaude && !wantAgents) { wantClaude = YES; wantAgents = YES; }
            return cmdInstallSkill(wantClaude, wantAgents, force);
        }

        notekit_disclaim_if_needed(argc, (char **)argv);

        // Load NotesShared framework and CoreData context (only for commands that need it)
        loadFramework();

        // Resolve keyword args: --title, --name, --text, --query, --search-text, --new-title
        // Keyword args take priority over positional args
        NSString *kwTitle = opts[@"title"];
        NSString *kwName = opts[@"name"];
        NSString *kwText = opts[@"text"];
        NSString *kwQuery = opts[@"query"];
        NSString *kwSearchText = opts[@"search-text"];
        NSString *kwNewTitle = opts[@"new-title"];

        NSString *folderName = opts[@"folder"];
        id viewContext = getViewContext();

        if ([command isEqualToString:@"folders"]) {
            return cmdFolders(viewContext);

        } else if ([command isEqualToString:@"list"]) {
            NSUInteger limit = opts[@"limit"] ? [opts[@"limit"] integerValue] : 50;
            return cmdList(viewContext, folderName, limit);

        } else if ([command isEqualToString:@"get"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID && !kwTitle) { fprintf(stderr, "Error: --title or --id required\n"); usage(); return 1; }
            if (noteID) {
                id note = findNoteByID(viewContext, noteID);
                if (!note) errorExit([NSString stringWithFormat:@"Note not found with id: %@", noteID]);
                return cmdGetNote(note);
            }
            return cmdGet(viewContext, kwTitle, folderName, [opts[@"exact"] isEqualToString:@"true"]);

        } else if ([command isEqualToString:@"read"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID && !kwTitle) { fprintf(stderr, "Error: --title or --id required\n"); usage(); return 1; }
            if (noteID) {
                id note = findNoteByID(viewContext, noteID);
                if (!note) errorExit([NSString stringWithFormat:@"Note not found with id: %@", noteID]);
                return cmdReadNote(note);
            }
            return cmdRead(viewContext, kwTitle, folderName);

        } else if ([command isEqualToString:@"read-attrs"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID && !kwTitle) { fprintf(stderr, "Error: --title or --id required\n"); usage(); return 1; }
            if (noteID) {
                id note = findNoteByID(viewContext, noteID);
                if (!note) errorExit([NSString stringWithFormat:@"Note not found with id: %@", noteID]);
                return cmdReadAttrsNote(note);
            }
            return cmdReadAttrs(viewContext, kwTitle, folderName);

        } else if ([command isEqualToString:@"read-structured"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID && !kwTitle) { fprintf(stderr, "Error: --title or --id required\n"); usage(); return 1; }
            if (noteID) {
                id note = findNoteByID(viewContext, noteID);
                if (!note) errorExit([NSString stringWithFormat:@"Note not found with id: %@", noteID]);
                return cmdReadStructuredNote(note);
            }
            return cmdReadStructured(viewContext, kwTitle, folderName);

        } else if ([command isEqualToString:@"read-markdown"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID && !kwTitle) { fprintf(stderr, "Error: --title or --id required\n"); usage(); return 1; }
            if (noteID) {
                id note = findNoteByID(viewContext, noteID);
                if (!note) errorExit([NSString stringWithFormat:@"Note not found with id: %@", noteID]);
                return cmdReadMarkdownNote(note);
            }
            id note = requireSingleNote(viewContext, kwTitle, folderName);
            return cmdReadMarkdownNote(note);

        } else if ([command isEqualToString:@"write-markdown"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            id note = findNoteByID(viewContext, noteID);
            if (!note) errorExit([NSString stringWithFormat:@"Note not found with id: %@", noteID]);
            BOOL dryRun = [opts[@"dry-run"] isEqualToString:@"true"];
            BOOL backupFlag = [opts[@"backup"] isEqualToString:@"true"];
            BOOL diffMode = [opts[@"diff"] isEqualToString:@"true"];
            BOOL allowEmpty = [opts[@"allow-empty"] isEqualToString:@"true"];
            return cmdWriteMarkdownNote(note, viewContext, dryRun, backupFlag, diffMode, allowEmpty);

        } else if ([command isEqualToString:@"set-attr"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!opts[@"offset"] || !opts[@"length"]) { fprintf(stderr, "Error: --offset and --length required\n"); usage(); return 1; }
            return cmdSetAttr(viewContext, noteID,
                [opts[@"offset"] integerValue], [opts[@"length"] integerValue], opts);

        } else if ([command isEqualToString:@"move"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!opts[@"to"]) { fprintf(stderr, "Error: --to required\n"); usage(); return 1; }
            return cmdMoveNote(viewContext, noteID, opts[@"to"]);

        } else if ([command isEqualToString:@"search"]) {
            if (!kwQuery) { fprintf(stderr, "Error: --query required\n"); usage(); return 1; }
            return cmdSearch(viewContext, kwQuery, folderName);

        } else if ([command isEqualToString:@"pin"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            return cmdPin(viewContext, noteID, YES);

        } else if ([command isEqualToString:@"unpin"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            return cmdPin(viewContext, noteID, NO);

        } else if ([command isEqualToString:@"duplicate"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            return cmdDuplicate(viewContext, noteID, kwNewTitle);

        } else if ([command isEqualToString:@"create-folder"]) {
            if (!kwName) { fprintf(stderr, "Error: --name required\n"); usage(); return 1; }
            return cmdCreateFolder(viewContext, kwName, opts[@"parent"]);

        } else if ([command isEqualToString:@"delete-folder"]) {
            if (!kwName) { fprintf(stderr, "Error: --name required\n"); usage(); return 1; }
            return cmdDeleteFolder(viewContext, kwName);

        } else if ([command isEqualToString:@"create-empty"]) {
            if (!folderName) { fprintf(stderr, "Error: --folder required\n"); usage(); return 1; }
            return cmdCreateEmpty(viewContext, folderName);

        } else if ([command isEqualToString:@"create-markdown"]) {
            if (!folderName) { fprintf(stderr, "Error: --folder required\n"); usage(); return 1; }
            if (!kwTitle) { fprintf(stderr, "Error: --title required\n"); usage(); return 1; }
            BOOL diffMode = [opts[@"diff"] isEqualToString:@"true"];
            return cmdCreateMarkdown(viewContext, folderName, kwTitle, diffMode);

        } else if ([command isEqualToString:@"create"]) {
            if (!folderName) { fprintf(stderr, "Error: --folder required\n"); usage(); return 1; }
            if (!kwTitle) { fprintf(stderr, "Error: --title required\n"); usage(); return 1; }
            NSString *body = opts[@"body"];
            NSInteger styleVal = -1;
            if (opts[@"style"]) {
                if (!isStrictInteger(opts[@"style"], &styleVal)) {
                    errorExit(@"--style must be a number. Valid styles: 0=title, 1=heading, 2=subheading, 3=body, 100=dash-list, 102=numbered-list, 103=checklist");
                }
                if (!isValidStyle(styleVal)) {
                    errorExit(@"Invalid --style value. Valid styles: 0=title, 1=heading, 2=subheading, 3=body, 100=dash-list, 102=numbered-list, 103=checklist");
                }
            }
            return cmdCreate(viewContext, folderName, kwTitle, body, styleVal);

        } else if ([command isEqualToString:@"delete"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            return cmdDelete(viewContext, noteID);

        } else if ([command isEqualToString:@"append"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!kwText) { fprintf(stderr, "Error: --text required\n"); usage(); return 1; }
            NSInteger styleVal = -1;
            if (opts[@"style"]) {
                if (!isStrictInteger(opts[@"style"], &styleVal)) {
                    errorExit(@"--style must be a number. Valid styles: 0=title, 1=heading, 2=subheading, 3=body, 4=code-block, 100=bullet-list, 101=dash-list, 102=numbered-list, 103=checklist");
                }
                if (!isValidStyle(styleVal)) {
                    errorExit(@"Invalid --style value. Valid styles: 0=title, 1=heading, 2=subheading, 3=body, 4=code-block, 100=bullet-list, 101=dash-list, 102=numbered-list, 103=checklist");
                }
            }
            return cmdAppend(viewContext, noteID, kwText, styleVal);

        } else if ([command isEqualToString:@"insert"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!kwText) { fprintf(stderr, "Error: --text required\n"); usage(); return 1; }
            if (!opts[@"position"]) { fprintf(stderr, "Error: --position required\n"); usage(); return 1; }
            NSInteger styleVal = -1;
            if (opts[@"style"]) {
                if (!isStrictInteger(opts[@"style"], &styleVal)) {
                    errorExit(@"--style must be a number. Valid styles: 0=title, 1=heading, 2=subheading, 3=body, 4=code-block, 100=bullet-list, 101=dash-list, 102=numbered-list, 103=checklist");
                }
                if (!isValidStyle(styleVal)) {
                    errorExit(@"Invalid --style value. Valid styles: 0=title, 1=heading, 2=subheading, 3=body, 4=code-block, 100=bullet-list, 101=dash-list, 102=numbered-list, 103=checklist");
                }
            }
            return cmdInsert(viewContext, noteID, kwText, [opts[@"position"] integerValue],
                [opts[@"body-offset"] isEqualToString:@"true"], styleVal);

        } else if ([command isEqualToString:@"insert-image"]) {
            if (![opts[@"id"] length] || ![opts[@"file"] length]) errorExit(@"insert-image requires --id and --file");
            NSInteger position = -1;
            if (opts[@"position"] && (!isStrictInteger(opts[@"position"], &position) || position < 0))
                errorExit(@"--position must be a non-negative integer");
            return cmdInsertImage(viewContext, opts[@"id"], opts[@"file"], position,
                [opts[@"body-offset"] isEqualToString:@"true"], opts[@"view"]);

        } else if ([command isEqualToString:@"delete-attachment"]) {
            if (![opts[@"id"] length] || ![opts[@"attachment"] length]) errorExit(@"delete-attachment requires --id and --attachment");
            return cmdDeleteAttachment(viewContext, opts[@"id"], opts[@"attachment"]);

        } else if ([command isEqualToString:@"delete-range"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!opts[@"start"] || !opts[@"length"]) { fprintf(stderr, "Error: --start and --length required\n"); usage(); return 1; }
            return cmdDeleteRange(viewContext, noteID, [opts[@"start"] integerValue], [opts[@"length"] integerValue],
                [opts[@"body-offset"] isEqualToString:@"true"]);

        } else if ([command isEqualToString:@"search-offset"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!kwText) { fprintf(stderr, "Error: --text required\n"); usage(); return 1; }
            BOOL caseInsensitive = [opts[@"case-insensitive"] isEqualToString:@"true"];
            return cmdSearchOffset(viewContext, noteID, kwText, caseInsensitive);

        } else if ([command isEqualToString:@"replace"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!opts[@"search"] || !opts[@"replacement"]) { fprintf(stderr, "Error: --search and --replacement required\n"); usage(); return 1; }
            return cmdReplace(viewContext, noteID, opts[@"search"], opts[@"replacement"]);

        } else if ([command isEqualToString:@"delete-line"]) {
            NSString *noteID = opts[@"id"];
            if (!noteID || noteID.length == 0) { fprintf(stderr, "Error: --id required\n"); usage(); return 1; }
            if (!kwSearchText) { fprintf(stderr, "Error: --search-text required\n"); usage(); return 1; }
            return cmdDeleteLine(viewContext, noteID, kwSearchText);

        } else if ([command isEqualToString:@"get-link"]) {
            if (!opts[@"id"]) errorExit(@"get-link requires --id");
            return cmdGetLink(viewContext, opts[@"id"]);

        } else if ([command isEqualToString:@"add-link"]) {
            if (!opts[@"id"]) errorExit(@"add-link requires --id");
            if (!opts[@"target"]) errorExit(@"add-link requires --target");
            NSInteger position = opts[@"position"] ? [opts[@"position"] integerValue] : -1;
            return cmdAddLink(viewContext, opts[@"id"], opts[@"target"], opts[@"text"], position);

        } else if ([command isEqualToString:@"add-note-link"]) {
            if (!opts[@"id"]) errorExit(@"add-note-link requires --id");
            if (!opts[@"target"]) errorExit(@"add-note-link requires --target");
            NSInteger position = opts[@"position"] ? [opts[@"position"] integerValue] : -1;
            return cmdAddNoteLink(viewContext, opts[@"id"], opts[@"target"], position);

        } else if ([command isEqualToString:@"export"]) {
            NSString *outputPath = opts[@"output"];
            if (!outputPath || outputPath.length == 0) { fprintf(stderr, "Error: --output required\n"); usage(); return 1; }
            BOOL preserveRoundTrip = [opts[@"preserve-round-trip"] isEqualToString:@"true"];
            NSSet *metadataFields = nil;
            NSString *metadataArg = opts[@"metadata"];
            if (metadataArg && metadataArg.length > 0) {
                NSSet *valid = [NSSet setWithArray:@[
                    @"id", @"account", @"pinned", @"locked",
                    @"hasChecklist", @"hasTags", @"attachmentCount",
                    @"snippet", @"url"
                ]];
                NSMutableSet *requested = [NSMutableSet set];
                for (NSString *part in [metadataArg componentsSeparatedByString:@","]) {
                    NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                    if (trimmed.length == 0) continue;
                    if (![valid containsObject:trimmed]) {
                        fprintf(stderr, "Error: unknown metadata field '%s'. Valid: id, account, pinned, locked, hasChecklist, hasTags, attachmentCount, snippet, url\n", [trimmed UTF8String]);
                        return 1;
                    }
                    [requested addObject:trimmed];
                }
                metadataFields = requested;
            }
            return cmdExport(viewContext, outputPath, folderName, opts[@"format"], preserveRoundTrip, metadataFields, [opts[@"metadata-json"] isEqualToString:@"true"]);

        } else if ([command isEqualToString:@"import"]) {
            NSString *inputPath = opts[@"input"];
            if (!inputPath || inputPath.length == 0) { fprintf(stderr, "Error: --input required\n"); usage(); return 1; }
            return cmdImport(viewContext, inputPath, folderName, [opts[@"metadata-json"] isEqualToString:@"true"]);

        } else if ([command isEqualToString:@"sync"]) {
            return cmdSync(viewContext, opts[@"dir"], folderName, opts[@"state"], [opts[@"dry-run"] isEqualToString:@"true"]);

        } else if ([command isEqualToString:@"sync-daemon"]) {
            NSTimeInterval interval = opts[@"interval"] ? [opts[@"interval"] doubleValue] : 5;
            return cmdSyncDaemon(viewContext, opts[@"dir"], folderName, opts[@"state"], interval, [opts[@"dry-run"] isEqualToString:@"true"]);

        } else if ([command isEqualToString:@"sync-resolve-conflict"]) {
            return cmdSyncResolveConflict(viewContext, opts[@"file"], opts[@"dir"], folderName, opts[@"state"], [opts[@"keep-conflict"] isEqualToString:@"true"]);

        } else if ([command isEqualToString:@"test"]) {
            return cmdTest(viewContext);

        } else {
            // Should not reach here — unknown commands are caught above
            fprintf(stderr, "Unknown command: %s\n", [command UTF8String]);
            usage();
            return 1;
        }
    }
}
