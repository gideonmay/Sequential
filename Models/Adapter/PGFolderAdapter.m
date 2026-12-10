/* Copyright © 2007-2009, The Sequential Project
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
    * Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
    * Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.
    * Neither the name of the the Sequential Project nor the
      names of its contributors may be used to endorse or promote products
      derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE SEQUENTIAL PROJECT ''AS IS'' AND ANY
EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE SEQUENTIAL PROJECT BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE. */

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "PGFolderAdapter.h"
#import <sys/event.h>

// Models
#import "PGDocument.h"
#import "PGNode.h"
#import "PGResourceIdentifier.h"
#import "PGResourceDataProvider.h"
#import "PGDataProvider.h"

// Controllers
#import "PGDocumentController.h"

// Other Sources
#import "PGFoundationAdditions.h"

static NSArray *PGIgnoredPaths = nil;

@interface PGDiskFolderDataProvider : PGResourceDataProvider	//	2023/10/22
@end

//	MARK: -
@implementation PGDiskFolderDataProvider

//	MARK: PGDataProvider
- (NSString *)UTIType
{
	if (@available(macOS 11.0, *))
		return UTTypeFolder.identifier;
	else
		return (NSString *)kUTTypeFolder;
}
- (OSType)typeCode
{
	return 'fold';
}

@end

//	2026/12/08 added
static NSArray<NSURLResourceKey> *
PGFolderScanKeys(void)
{
	return @[NSURLIsHiddenKey, NSURLIsDirectoryKey, NSURLIsPackageKey, NSURLTypeIdentifierKey,
		NSURLFileResourceTypeKey, NSURLIsRegularFileKey, NSURLFileSizeKey, NSURLLocalizedNameKey,
		NSURLContentModificationDateKey, NSURLCreationDateKey];
}

@interface PGFolderScanEntry : NSObject
@property (nonatomic, strong) NSURL *URL;
@property (nonatomic, copy) NSDictionary<NSURLResourceKey, id> *values;
@property (nonatomic, strong) NSData *bookmark;	//	nil when the scan didn't make them
@end
@implementation PGFolderScanEntry
@end

@interface PGFolderAdapter ()
@property (nonatomic, assign) BOOL deferred;	//	2026/12/08 added: not loaded with its parent folder yet
@property (nonatomic, assign) BOOL scanning;	//	2026/12/08 added: being scanned on a background queue
@end

//	MARK: -
@implementation PGFolderAdapter

//	MARK: +NSObject

+ (void)initialize
{
	if([PGFolderAdapter class] != self) return;
	PGIgnoredPaths = @[@"/net", @"/etc", @"/home", @"/tmp", @"/var", @"/mach_kernel.ctfsys", @"/mach.sym"];
}

//	MARK: +PGDataProviderCustomizing

//	2023/10/22
+ (PGDataProvider *)customDataProviderWithResourceIdentifier:(PGResourceIdentifier *)ident displayableName:(NSString *)name
{
	if(!ident.isFileIdentifier)
		return nil;
	NSURL *const URL = ident.URL;
	NSError *error = nil;
	NSURLFileResourceType value = nil;
	BOOL const b = [URL getResourceValue:&value forKey:NSURLFileResourceTypeKey error:&error];
	if(!b || error || ![value isEqual:NSURLFileResourceTypeDirectory])
		return nil;
#if __has_feature(objc_arc)
	return [[PGDiskFolderDataProvider alloc] initWithResourceIdentifier:ident displayableName:name];
#else
	return [[[PGDiskFolderDataProvider alloc] initWithResourceIdentifier:ident displayableName:name] autorelease];
#endif
}

//	MARK: - PGFolderAdapter

static
BOOL
IsPackage(NSURL* URL) {
#if 1	//	2021/07/21
	id value = nil;
	NSError* error = nil;
	BOOL b = [URL getResourceValue:&value forKey:NSURLIsPackageKey error:&error];
	return b ? ![value isEqual:@NO] : YES;
//	return [URL getResourceValue:&value forKey:NSURLIsPackageKey error:&error] && ![value isEqual:@NO];
#else
	LSItemInfoRecord info;
	return LSCopyItemInfoForURL((CFURLRef)URL, kLSRequestBasicFlagsOnly, &info) == noErr &&
			0 != (info.flags & kLSItemInfoIsPackage);
#endif
}


//	MARK: - 2026/12/08 added: folders are scanned without making the nodes, so
//	that it can be done on a background queue; the nodes are then made from the
//	scan without asking the file system again (each request is a round trip on
//	a network volume, and the volume may serve only one at a time)

//	any thread; progress (optional) is called for each entry and returns NO to stop
static NSArray<PGFolderScanEntry *> *
PGScanFolder(NSURL *URL, BOOL makeBookmarks, BOOL (^progress)(NSURL *entryURL))
{
	NSMutableArray<PGFolderScanEntry *> *const entries = [NSMutableArray array];
	if(!URL || IsPackage(URL)) return entries;
	NSArray<NSURLResourceKey> *const keys = PGFolderScanKeys();
	//	the attributes are fetched with the listing (in bulk)
	NSArray<NSURL *> *const URLs = [[NSFileManager new] contentsOfDirectoryAtURL:URL
		includingPropertiesForKeys:keys options:kNilOptions error:NULL];
	for(NSURL *const entryURL in URLs) {
		@autoreleasepool {
			if(progress && !progress(entryURL)) break;
			if([PGIgnoredPaths containsObject:entryURL.path]) continue;
			NSDictionary<NSURLResourceKey, id> *values = [entryURL resourceValuesForKeys:keys error:NULL];
			if(!values || ![values[NSURLIsHiddenKey] isEqual:@NO]) continue;	//	not visible in the Finder
			//	2026/12/09 a symbolic link is replaced by the file or folder it
			//	points to (reading, Move to Trash, tags and Show in Finder act on
			//	that), shown under the link's name; eg, a folder of links made by
			//	Scripts/sequential-tag. A broken link is skipped
			NSURL *fileURL = entryURL;
			if([values[NSURLFileResourceTypeKey] isEqual:NSURLFileResourceTypeSymbolicLink]) {
				fileURL = entryURL.URLByResolvingSymlinksInPath;
				NSMutableDictionary<NSURLResourceKey, id> *const targetValues = [[fileURL resourceValuesForKeys:keys error:NULL] mutableCopy];
				if(!targetValues || [fileURL isEqual:entryURL] ||
				   [targetValues[NSURLFileResourceTypeKey] isEqual:NSURLFileResourceTypeSymbolicLink]) continue;
				if(values[NSURLLocalizedNameKey]) targetValues[NSURLLocalizedNameKey] = values[NSURLLocalizedNameKey];
				values = targetValues;
			}
			PGFolderScanEntry *const entry = [PGFolderScanEntry new];
			entry.URL = fileURL;
			entry.values = values;
			//	a request per file (~25 ms each on a slow volume): the main thread
			//	leaves them to -[PGDocument _makeBookmarkDataInBackground]
			if(makeBookmarks) entry.bookmark = [fileURL bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
				includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
			[entries addObject:entry];
		}
	}
	return entries;
}


- (NSURL *)_folderURL
{
	return [((PGDataProvider *)self.dataProvider).identifier URLByFollowingAliases:YES];
}
- (void)_setChildrenFromScan:(NSArray<PGFolderScanEntry *> *)entries
{
	NSAssert(NSThread.isMainThread, @"");
	self.deferred = NO;
	self.document.processingNodes = YES;
	NSMutableArray *const oldPages = [self.unsortedChildren mutableCopy];
	NSMutableArray *const newPages = [NSMutableArray array];
	NSMutableArray<PGDisplayableIdentifier *> *const identifiersNeedingBookmarks = [NSMutableArray array];
	PGDocumentController *const dc = [PGDocumentController sharedDocumentController];
	for(PGFolderScanEntry *const entry in entries) {
		@autoreleasepool {
			NSURL *const pageURL = entry.URL;
			NSDictionary<NSURLResourceKey, id> *const values = entry.values;
			if(dc.loadingProgressWantsThumbnail &&	//	2026/10/28 added
			   [[UTType typeWithIdentifier:values[NSURLTypeIdentifierKey]] conformsToType:UTTypeImage])
				[dc addLoadingProgressThumbnailFromURL:pageURL];

			PGDisplayableIdentifier *const pageIdent = [pageURL PG_displayableIdentifierWithBookmarkData:entry.bookmark naturalDisplayName:values[NSURLLocalizedNameKey]];
			if(!pageIdent) continue;
			if(pageIdent.URLNeedingBookmarkData) [identifiersNeedingBookmarks addObject:pageIdent];
			BOOL const isFolder = [values[NSURLFileResourceTypeKey] isEqual:NSURLFileResourceTypeDirectory];
			if(!isFolder) {
				//	the icon of its type: the file's own icon is looked up on disk
				UTType *const type = [UTType typeWithIdentifier:values[NSURLTypeIdentifierKey]];
				if(type) pageIdent.icon = [NSWorkspace.sharedWorkspace iconForContentType:type];
			}
			PGNode *node = [self childForIdentifier:pageIdent];
			if(node) {
				[oldPages removeObjectIdenticalTo:node];
				PGDataProvider *const dataProvider = node.dataProvider;
				if([dataProvider isKindOfClass:[PGResourceDataProvider class]])
					((PGResourceDataProvider *)dataProvider).resourceValues = values;
				[node noteFileEventDidOccurDirect:NO];
			} else {
				node = [[PGNode alloc] initWithParent:self identifier:pageIdent];
				PGResourceDataProvider *const dataProvider = isFolder ?
					[[PGDiskFolderDataProvider alloc] initWithResourceIdentifier:pageIdent displayableName:nil] :
					[[PGResourceDataProvider alloc] initWithResourceIdentifier:pageIdent displayableName:nil];
				dataProvider.resourceValues = values;
				node.dataProvider = dataProvider;
			}
			if(node) [newPages addObject:node];
		}
	}
	[self setUnsortedChildren:newPages presortedOrder:PGUnsorted];
	[self.document noteIdentifiersNeedingBookmarkData:identifiersNeedingBookmarks];
	self.document.processingNodes = NO;
}
- (void)createChildren
{
	//	2026/12/08 scans the folder, then makes the nodes
	PGDocumentController *const dc = [PGDocumentController sharedDocumentController];	//	2026/10/28 added
	NSArray<PGFolderScanEntry *> *const entries = PGScanFolder(self._folderURL, NO, ^BOOL(NSURL *entryURL) {
		if(dc.loadingProgressStopped) return NO;
		[dc noteLoadingProgressForPath:entryURL.path];
		return YES;
	});
	[self _setChildrenFromScan:entries];
}

//	MARK: - 2026/12/08 added: subfolders are loaded after the first image is shown

- (BOOL)shouldRecursivelyCreateChildren
{
	//	a subfolder isn't loaded with its folder: the document loads it in the
	//	background (-loadDeferredFolderInBackground:) once the first image is
	//	shown, or when a page in it is needed (-loadDeferredChildrenIfAllowed)
	if(self.parentAdapter && self.node != [PGResourceAdapter nodeReloadingIgnoringMaxDepth] &&
	   ![PGDocumentController sharedDocumentController].loadingProgressStopped &&
	   [super shouldRecursivelyCreateChildren]) {
		self.deferred = YES;
		PGDocument *const document = self.document;
		document.hasDeferredArchives = YES;
		[document noteDeferredFolder];
		return NO;
	}
	return [super shouldRecursivelyCreateChildren];
}
- (void)_loadDeferredFolder
{
	self.deferred = NO;	//	not to be applied again by a background scan
	PGDocumentController *const dc = [PGDocumentController sharedDocumentController];
	[dc beginLoadingProgressWithName:self.node.identifier.displayName];
	//	see -[PGArchiveAdapter _loadDeferredArchive]
	[PGResourceAdapter performWithoutLoadingDeferredContainers:^{
		[self createChildren];
	}];
	[dc endLoadingProgress];
}
- (BOOL)loadDeferredChildrenIfAllowed
{
	//	not +loadsDeferredContainerOfNode:, whose test (eg, the tag filter) is for archives
	if(!self.deferred || !PGResourceAdapter.loadsDeferredContainers) return NO;
	[self _loadDeferredFolder];
	return YES;
}
- (BOOL)isDeferredContainerOfIdentifier:(PGResourceIdentifier *)ident
{
	if(!self.deferred) return NO;
	NSString *const folderPath = ((PGDataProvider *)self.dataProvider).identifier.storedPath;
	NSString *const path = ident.storedPath ? ident.storedPath : [ident superURLByFollowingAliases:NO].path;
	return folderPath && [path hasPrefix:[folderPath stringByAppendingString:@"/"]];
}
- (PGNode *)nodeForIdentifier:(PGResourceIdentifier *)ident
{
	//	eg, a bookmark of a page in the folder
	if(!PGResourceAdapter.loadingDeferredContainersIsSuspended && [self isDeferredContainerOfIdentifier:ident]) [self _loadDeferredFolder];
	return [super nodeForIdentifier:ident];
}
- (PGContainerAdapter *)sortedFirstDeferredFolder
{
	if(self.deferred) return self.scanning ? nil : self;
	return [super sortedFirstDeferredFolder];
}
- (void)addDeferredFolders:(NSMutableArray<PGContainerAdapter *> *)folders archives:(NSMutableArray<PGContainerAdapter *> *)archives includingBusy:(BOOL)busy	//	2026/12/10 added
{
	if(!self.deferred) return [super addDeferredFolders:folders archives:archives includingBusy:busy];
	if(busy || !self.scanning) [folders addObject:self];
}
- (void)loadDeferredFolderInBackground:(void (^)(void))completion
{
	NSParameterAssert(self.deferred && !self.scanning);
	self.scanning = YES;
	NSURL *const URL = ((PGDataProvider *)self.dataProvider).identifier.URL;	//	cached, not resolved
	__weak PGFolderAdapter *const weakSelf = self;
	dispatch_async(PGResourceAdapter.backgroundLoadingQueue, ^{
		NSArray<PGFolderScanEntry *> *entries;
		@autoreleasepool {
			entries = PGScanFolder(URL, YES, nil);
		}
		[PGResourceAdapter performOnMainQueueWhenNotLoading:^{
			PGFolderAdapter *const strongSelf = weakSelf;
			strongSelf.scanning = NO;
			//	it may have been loaded meanwhile (eg, a page in it was needed),
			//	replaced or removed
			if(strongSelf.deferred && strongSelf.node.resourceAdapter == strongSelf && strongSelf.document)
				[strongSelf _setChildrenFromScan:entries];
			completion();
		}];
	});
}

//	MARK: - PGResourceAdapter

- (void)load
{
	[self createChildren];
	[self.node loadFinishedForAdapter:self];
}

//	MARK: - <PGResourceAdapting>

- (void)noteFileEventDidOccurDirect:(BOOL)flag
{
	if(!((PGDataProvider *)self.dataProvider).identifier.hasTarget) [self.node removeFromDocument];
	else if(flag) [self createChildren];
}

@end
