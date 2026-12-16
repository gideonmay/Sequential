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
#import "PGDocument.h"

// Models
#import "PGNode.h"
#import "PGContainerAdapter.h"
#import "PGFolderAdapter.h"	//	2026/12/08 added
#import "PGArchiveAdapter.h"	//	2026/12/08 added
#import "PGGenericImageAdapter.h"
#import "PGResourceIdentifier.h"
#import "PGSubscription.h"
#import "PGBookmark.h"

// Views
#import "PGImageView.h"

// Controllers
#import "PGDocumentController.h"
#import "PGBookmarkController.h"
#import "PGDisplayController.h"

// Other Sources
#import "PGFoundationAdditions.h"
#import "PGGeometry.h"
#import "PGAppKitAdditions.h"	//	2026/12/16 added

NSString *const PGDocumentWillRemoveNodesNotification          = @"PGDocumentWillRemoveNodes";
NSString *const PGDocumentSortedNodesDidChangeNotification     = @"PGDocumentSortedNodesDidChange";
NSString *const PGDocumentNodeIsViewableDidChangeNotification  = @"PGDocumentNodeIsViewableDidChange";
NSString *const PGDocumentNodeThumbnailDidChangeNotification   = @"PGDocumentNodeThumbnailDidChange";
NSString *const PGDocumentNodeDisplayNameDidChangeNotification = @"PGDocumentNodeDisplayNameDidChange";

NSString *const PGDocumentNodeKey = @"PGDocumentNode";
NSString *const PGDocumentRemovedChildrenKey = @"PGDocumentRemovedChildren";
NSString *const PGDocumentUpdateRecursivelyKey = @"PGDocumentUpdateRecursively";

//#define PGDocumentMaxCachedNodes 3	//	too small (machines now have 8GB+ of RAM)
#define PGDocumentMaxCachedNodes 128	//	2023/10/21 this should not be a hardcoded number; it should use a heuristic based on the app's resource useage

#if __has_feature(objc_arc)

@interface PGDocument () <NSMenuDelegate>	//	2026/12/16 NSMenuDelegate added: builds the Page menu when it opens

@property (nonatomic, strong) PGSubscription *subscription;
@property (nonatomic, strong) NSMutableArray<PGNode *> *cachedNodes;
@property (nonatomic, strong) NSOperationQueue *operationQueue;

@property (nonatomic, strong) PGNode *storedNode;
@property (nonatomic, strong) PGImageView *storedImageView;
@property (nonatomic, assign) NSSize storedOffset;
@property (nonatomic, strong) NSString *storedQuery;
@property (nonatomic, assign) NSRect storedFrame;

@property (nonatomic, strong) PGDisplayableIdentifier *initialIdentifier;
@property (nonatomic, assign) BOOL openedBookmark;
//@property (nonatomic, strong) PGDisplayController *displayController;
@property (nonatomic, strong) NSMenu *pageMenu;
@property (nonatomic, strong) PGActivity *activity;

@property (nonatomic, assign) NSUInteger processingNodeCount;
@property (nonatomic, strong) NSUndoManager *undoManager;	//	2026/10/28 added
@property (nonatomic, assign) BOOL sortedChildrenChanged;
@property (nonatomic, assign) BOOL loadsInBackground;	//	2026/12/08 added: once it has a window
@property (nonatomic, assign) BOOL backgroundLoadScheduled;	//	2026/12/08 added
@property (nonatomic, assign) BOOL loadingInBackground;	//	2026/12/08 added
@property (nonatomic, strong) NSMutableArray<PGResourceIdentifier *> *identifiersNeedingBookmarkData;	//	2026/12/08 added
@property (nonatomic, strong) NSMutableArray<PGNode *> *shuffledPages;	//	2026/12/10 added: nil until needed
@property (nonatomic, assign) BOOL shuffledPagesChanged;	//	2026/12/10 added: the tree changed since the list was updated

- (PGNode *)_initialNode;
- (void)_setInitialIdentifier:(PGResourceIdentifier *)ident;
- (void)_closeWithFileSystemObjectDeleted:(BOOL)deleted;

@end

#else

@interface PGDocument(Private)

- (PGNode *)_initialNode;
- (void)_setInitialIdentifier:(PGResourceIdentifier *)ident;
- (void)_closeWithFileSystemObjectDeleted:(BOOL)deleted;

@end

#endif

//	MARK: -
@implementation PGDocument

- (instancetype)initWithIdentifier:(PGDisplayableIdentifier *)ident
{
	if((self = [self init])) {
#if __has_feature(objc_arc)
		_rootIdentifier = ident;
#else
		_rootIdentifier = [ident retain];
#endif
		_folderMaxDepth = [[NSUserDefaults standardUserDefaults] integerForKey:PGMaxDepthKey];	//	2026/10/28 added
		_node = [[PGNode alloc] initWithParent:self identifier:ident];
		_node.dataProvider = [PGDataProvider providerWithResourceIdentifier:ident];
		[_rootIdentifier PG_addObserver:self selector:@selector(identifierIconDidChange:) name:PGDisplayableIdentifierIconDidChangeNotification];
#if __has_feature(objc_arc)
		_subscription = [_rootIdentifier subscriptionWithDescendents:YES];
#else
		_subscription = [[_rootIdentifier subscriptionWithDescendents:YES] retain];
#endif
		[_subscription PG_addObserver:self selector:@selector(subscriptionEventDidOccur:) name:PGSubscriptionEventDidOccurNotification];
		[self noteSortedChildrenDidChange];
	}
	return self;
}
- (instancetype)initWithURL:(NSURL *)aURL
{
	return [self initWithIdentifier:aURL.PG_displayableIdentifier];
}
- (instancetype)initWithBookmark:(PGBookmark *)aBookmark
{
	if((self = [self initWithIdentifier:aBookmark.documentIdentifier])) {
		[self openBookmark:aBookmark];
	}
	return self;
}

//	MARK: -

#if !__has_feature(objc_arc)
- (PGDisplayController *)displayController
{
	return [[_displayController retain] autorelease];
}
#endif
- (void)setDisplayController:(PGDisplayController *)controller
{
	if(controller == _displayController) return;
	if(_displayController.activeDocument == self)
		[_displayController setActiveDocument:nil closeIfAppropriate:YES];
#if __has_feature(objc_arc)
	_displayController = controller;
#else
	[_displayController release];
	_displayController = [controller retain];
#endif
	[_displayController setActiveDocument:self closeIfAppropriate:NO];
	[_displayController synchronizeWindowTitleWithDocumentName];
	//	2026/12/08 the subfolders and archives are loaded in the background
	self.loadsInBackground = !!controller;
	if(controller) [self _loadInBackgroundAfterDelay:0.0];
}
- (BOOL)isOnline
{
	return !self.rootIdentifier.isFileIdentifier;
}
- (NSMenu *)pageMenu
{
	return _pageMenu;
}
- (BOOL)isProcessingNodes
{
	return _processingNodeCount > 0;
}
- (void)setProcessingNodes:(BOOL)flag
{
	NSParameterAssert(flag || _processingNodeCount);
	_processingNodeCount += flag ? 1 : -1;
	if(!_processingNodeCount && _sortedChildrenChanged) [self noteSortedChildrenDidChange];
}

//	MARK: -

- (void)getStoredNode:(out PGNode **)outNode imageView:(out PGImageView **)outImageView offset:(out NSSize *)outOffset query:(out NSString **)outQuery
{
	if(_storedNode) {
#if __has_feature(objc_arc)
		*outNode = _storedNode;
#else
		*outNode = [_storedNode autorelease];
#endif
		_storedNode = nil;

#if __has_feature(objc_arc)
		*outImageView = _storedImageView;
#else
		*outImageView = [_storedImageView autorelease];
#endif
		_storedImageView = nil;

		*outOffset = _storedOffset;
#if __has_feature(objc_arc)
		*outQuery = _storedQuery;
#else
		*outQuery = [_storedQuery autorelease];
#endif
		_storedQuery = nil;
	} else {
		*outNode = self._initialNode;
#if __has_feature(objc_arc)
		*outImageView = [PGImageView new];
#else
		*outImageView = [[[PGImageView alloc] init] autorelease];
#endif
		*outQuery = @"";
	}
}
- (void)storeNode:(PGNode *)node imageView:(PGImageView *)imageView offset:(NSSize)offset query:(NSString *)query
{
#if __has_feature(objc_arc)
	_storedNode = node;
	_storedImageView = imageView;
#else
	[_storedNode autorelease];
	_storedNode = [node retain];
	[_storedImageView autorelease];
	_storedImageView = [imageView retain];
#endif
	_storedOffset = offset;
#if !__has_feature(objc_arc)
	[_storedQuery autorelease];
#endif
	_storedQuery = [query copy];
}

- (BOOL)getStoredWindowFrame:(out NSRect *)outFrame
{
	if(NSEqualRects(_storedFrame, NSZeroRect)) return NO;
	if(outFrame) *outFrame = _storedFrame;
	_storedFrame = NSZeroRect;
	return YES;
}
- (void)storeWindowFrame:(NSRect)frame
{
	NSParameterAssert(!NSEqualRects(frame, NSZeroRect));
	_storedFrame = frame;
}

//	MARK: -

- (void)createUI
{
	BOOL const new = !self.displayController;
	if(new) self.displayController = [PGDocumentController sharedDocumentController].displayControllerForNewDocument;
	else [self.displayController setActiveDocument:self closeIfAppropriate:NO];
	[[PGDocumentController sharedDocumentController] noteNewRecentDocument:self];
	[self.displayController showWindow:self];
	if(new && !_openedBookmark) {
		PGBookmark *const bookmark = [[PGBookmarkController sharedBookmarkController] bookmarkForIdentifier:self.rootIdentifier];
		//	2026/12/08 the bookmark is offered when its page, or the archive or
		//	folder it's in, is in the document; that is loaded when it's opened.
		//	Loading it here delayed the window (eg, ~15 s for an uncached RAR
		//	archive on a slow network volume)
		__block BOOL inDocument = NO;
		if(bookmark) [PGResourceAdapter performWithoutLoadingDeferredContainers:^{
			//	2026/12/08 or in a folder or archive that isn't loaded yet
			PGResourceAdapter *const root = self.node.resourceAdapter;
			inDocument = [root nodeForIdentifier:bookmark.fileIdentifier] || [root hasDeferredContainerOfIdentifier:bookmark.fileIdentifier];
		}];
		if(inDocument) [self.displayController offerToOpenBookmark:bookmark];
	}
}
- (void)close
{
	[self _closeWithFileSystemObjectDeleted:NO];
}

//	MARK: -	2026/12/08 added: subfolders, then archives, are loaded in the
//	background, one at a time, in sorted order (see -[PGFolderAdapter
//	shouldRecursivelyCreateChildren] and -[PGArchiveAdapter shouldRecursivelyCreateChildren])

- (void)noteDeferredFolder
{
	if(self.loadsInBackground) [self _loadInBackgroundAfterDelay:0.0];
}
- (void)noteIdentifiersNeedingBookmarkData:(NSArray<PGResourceIdentifier *> *)identifiers
{
	if(!identifiers.count) return;
	if(!self.identifiersNeedingBookmarkData) self.identifiersNeedingBookmarkData = [NSMutableArray array];
	[self.identifiersNeedingBookmarkData addObjectsFromArray:identifiers];
	if(self.loadsInBackground) [self _loadInBackgroundAfterDelay:0.0];
}
- (void)_makeBookmarkDataInBackground:(void (^)(void))completion
{
	//	the files of a folder that was scanned on the main thread: without
	//	bookmark data, a file that's renamed would lose its node (see
	//	-[PGAliasIdentifier isEqual:])
	NSRange const range = NSMakeRange(0, MIN(self.identifiersNeedingBookmarkData.count, (NSUInteger)100));
	NSArray<PGResourceIdentifier *> *const identifiers = [self.identifiersNeedingBookmarkData subarrayWithRange:range];
	[self.identifiersNeedingBookmarkData removeObjectsInRange:range];
	NSMutableArray *const URLs = [NSMutableArray arrayWithCapacity:identifiers.count];
	for(PGResourceIdentifier *const ident in identifiers) [URLs addObject:ident.URLNeedingBookmarkData ?: (id)NSNull.null];
	dispatch_async(PGResourceAdapter.backgroundLoadingQueue, ^{
		NSMutableArray *const bookmarks = [NSMutableArray arrayWithCapacity:URLs.count];
		for(id const URL in URLs) @autoreleasepool {
			NSData *const bookmark = URL == NSNull.null ? nil : [(NSURL *)URL bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
				includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
			[bookmarks addObject:bookmark ?: (id)NSNull.null];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			[identifiers enumerateObjectsUsingBlock:^(PGResourceIdentifier *ident, NSUInteger i, BOOL *stop) {
				if(bookmarks[i] != NSNull.null && [ident.URLNeedingBookmarkData isEqual:URLs[i]]) [ident setBookmarkDataIfNeeded:bookmarks[i]];
			}];
			completion();
		});
	});
}
- (void)_loadInBackgroundAfterDelay:(NSTimeInterval)delay
{
	if(self.backgroundLoadScheduled || self.loadingInBackground) return;
	self.backgroundLoadScheduled = YES;
	__weak PGDocument *const weakSelf = self;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		PGDocument *const strongSelf = weakSelf;
		strongSelf.backgroundLoadScheduled = NO;
		[strongSelf _loadNextInBackground];
	});
}
- (void)_loadNextInBackground
{
	if(!self.loadsInBackground) return;
	//	waits while the page is being read (the volume may serve one request at
	//	a time) and while something is loaded with the Loading panel (whose modal
	//	session runs this)
	if([PGDocumentController sharedDocumentController].showsLoadingProgress || self.displayController.activeNode.isReading)
		return [self _loadInBackgroundAfterDelay:0.25];
	__weak PGDocument *const weakSelf = self;
	void (^const completion)(void) = ^{
		PGDocument *const strongSelf = weakSelf;
		strongSelf.loadingInBackground = NO;
		[strongSelf _loadInBackgroundAfterDelay:0.0];
	};
	if(self.identifiersNeedingBookmarkData.count) {
		self.loadingInBackground = YES;
		return [self _makeBookmarkDataInBackground:completion];
	}
	//	the folders first, then the archives (their pages are counted once
	//	they're loaded)
	PGResourceAdapter *const root = self.node.resourceAdapter;
	PGFolderAdapter *folder;
	PGArchiveAdapter *archive;
	if(self.shufflesAllPages) {
		//	2026/12/10 a random one, so that the first pages don't all come from
		//	the first folder or archive
		NSMutableArray<PGContainerAdapter *> *const folders = [NSMutableArray array], *const archives = [NSMutableArray array];
		[root addDeferredFolders:folders archives:archives includingBusy:NO];
		folder = folders.count ? (PGFolderAdapter *)folders[arc4random_uniform((uint32_t)folders.count)] : nil;
		archive = folder || !archives.count ? nil : (PGArchiveAdapter *)archives[arc4random_uniform((uint32_t)archives.count)];
	} else {
		folder = (PGFolderAdapter *)root.sortedFirstDeferredFolder;
		archive = folder ? nil : (PGArchiveAdapter *)root.sortedFirstDeferredArchive;
	}
	if(!folder && !archive) return;
	self.loadingInBackground = YES;
	if(folder) [folder loadDeferredFolderInBackground:completion];
	else [archive loadDeferredArchiveInBackground:completion];
}

//	MARK: -	2026/12/10 added: Shuffle All Pages

- (BOOL)shufflesAllPages
{
	return (self.sortOrder & PGSortOrderMask) == PGSortShuffleAll;
}
//	the viewable pages in the tree that are loaded (without loading others), by
//	walking the children (stepping with -sortedViewableNodeNext: looks up each
//	node's index among its siblings); not folders or archives, which are
//	viewable while they're loading. Unloaded ones have nil sortedChildren
static void PGAddLoadedPages(PGNode *node, NSMutableArray<PGNode *> *pages)
{
	PGResourceAdapter *const adapter = node.resourceAdapter;
	if(adapter.isContainer) for(PGNode *const child in ((PGContainerAdapter *)adapter).sortedChildren) PGAddLoadedPages(child, pages);
	else if(node.isViewable) [pages addObject:node];
}
- (NSMutableArray<PGNode *> *)_loadedPages
{
	NSMutableArray<PGNode *> *const pages = [NSMutableArray array];
	[PGResourceAdapter performWithoutLoadingDeferredContainers:^{
		if(self.node) PGAddLoadedPages(self.node, pages);
	}];
	return pages;
}
static void PGShuffle(NSMutableArray *array, NSUInteger start)
{
	for(NSUInteger i = array.count; i > start + 1; i--) [array exchangeObjectAtIndex:i - 1 withObjectAtIndex:start + arc4random_uniform((uint32_t)(i - start))];
}
- (void)reshufflePagesStartingWith:(PGNode *)node
{
	_shuffledPages = [self _loadedPages];
	PGShuffle(_shuffledPages, 0);
	NSUInteger const i = node ? [_shuffledPages indexOfObjectIdenticalTo:node] : NSNotFound;
	if(i != NSNotFound) [_shuffledPages exchangeObjectAtIndex:i withObjectAtIndex:0];
	_shuffledPagesChanged = NO;
}
//	brings the list up to date with the tree: removed pages are dropped and
//	new ones are put at random places after current (they haven't been seen)
- (void)_updateShuffledPagesAfter:(PGNode *)current
{
	if(!_shuffledPages) return [self reshufflePagesStartingWith:current];
	if(!_shuffledPagesChanged) return;
	_shuffledPagesChanged = NO;
	NSMutableArray<PGNode *> *const pages = [self _loadedPages];
	//	by identity: -[PGNode isEqual:] compares identifiers (resolving their
	//	URLs), and their hash can change
	NSHashTable<PGNode *> *const inTree = [NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality];
	NSHashTable<PGNode *> *const inList = [NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality];
	for(PGNode *const page in pages) [inTree addObject:page];
	for(PGNode *const page in _shuffledPages) [inList addObject:page];
	NSUInteger i = current ? [_shuffledPages indexOfObjectIdenticalTo:current] : NSNotFound;
	NSIndexSet *const removed = [_shuffledPages indexesOfObjectsPassingTest:^BOOL(PGNode *page, NSUInteger idx, BOOL *stop) { return ![inTree containsObject:page]; }];
	if(i != NSNotFound) i -= [removed countOfIndexesInRange:NSMakeRange(0, i)];
	[_shuffledPages removeObjectsAtIndexes:removed];
	NSUInteger const after = i == NSNotFound ? 0 : i + 1;
	for(PGNode *const page in pages) {
		if([inList containsObject:page]) continue;
		[_shuffledPages insertObject:page atIndex:after + arc4random_uniform((uint32_t)(_shuffledPages.count - after + 1))];
	}
}
//	loads a random unloaded folder or archive (whose node passes test); NO if there's none
- (BOOL)_loadRandomDeferredContainerPassingTest:(BOOL (^)(PGNode *node))test
{
	NSMutableArray<PGContainerAdapter *> *const folders = [NSMutableArray array], *const archives = [NSMutableArray array];
	[self.node.resourceAdapter addDeferredFolders:folders archives:archives includingBusy:YES];
	if(test) [archives filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(PGContainerAdapter *archive, NSDictionary *bindings) { return test(archive.node); }]];
	NSMutableArray<PGContainerAdapter *> *const containers = folders.count ? folders : archives;
	while(containers.count) {
		NSUInteger const i = arc4random_uniform((uint32_t)containers.count);
		PGContainerAdapter *const container = containers[i];
		[containers removeObjectAtIndex:i];
		__block BOOL loaded = NO;
		if(test) [PGResourceAdapter performLoadingDeferredContainers:^{ loaded = [container loadDeferredChildrenIfAllowed]; } passingTest:test];
		else [PGResourceAdapter performLoadingDeferredContainers:^{ loaded = [container loadDeferredChildrenIfAllowed]; }];
		if(loaded) return YES;
	}
	return NO;
}
//	a page in the list that can be shown: viewable and still in the document
- (BOOL)_isShownPage:(PGNode *)page passingTest:(BOOL (^)(PGNode *node))test
{
	if(!page.isViewable || page.resourceAdapter.isContainer) return NO;
	PGNode *ancestor = page;
	while(ancestor.parentNode) ancestor = ancestor.parentNode;
	return ancestor == self.node && (!test || test(page));
}
- (PGNode *)shuffledPageAfter:(PGNode *)node forward:(BOOL)forward passingTest:(BOOL (^)(PGNode *node))test
{
	return [self shuffledPageAfter:node forward:forward passingTest:test loadingContainers:YES];
}
//	without loading, nil at the end of the loaded pages (to preload the next page)
- (PGNode *)shuffledPageAfter:(PGNode *)node forward:(BOOL)forward passingTest:(BOOL (^)(PGNode *node))test loadingContainers:(BOOL)load
{
	[self _updateShuffledPagesAfter:node];
	NSUInteger i = node ? [_shuffledPages indexOfObjectIdenticalTo:node] : NSNotFound;
	if(i == NSNotFound) return load ? [self shuffledPageFirst:forward passingTest:test] : nil;
	for(;;) {
		if(forward) {
			while(++i < _shuffledPages.count) if([self _isShownPage:_shuffledPages[i] passingTest:test]) return _shuffledPages[i];
			//	the end: the pages of a folder or archive that wasn't loaded yet
			if(!load || ![self _loadRandomDeferredContainerPassingTest:test]) return nil;
			[self _updateShuffledPagesAfter:node];
			i = [_shuffledPages indexOfObjectIdenticalTo:node];
			if(i == NSNotFound) return [self shuffledPageFirst:YES passingTest:test];
		} else {
			while(i-- > 0) if([self _isShownPage:_shuffledPages[i] passingTest:test]) return _shuffledPages[i];
			return nil;
		}
	}
}
//	pages that are shown again (eg, by Undo) go right after the current page
- (void)_moveShuffledPages:(NSArray<PGNode *> *)pages afterPage:(PGNode *)current
{
	if(!self.shufflesAllPages || !_shuffledPages) return;
	[self _updateShuffledPagesAfter:current];
	for(PGNode *const page in pages.reverseObjectEnumerator) {
		NSUInteger const i = [_shuffledPages indexOfObjectIdenticalTo:page];
		if(i == NSNotFound || page == current) continue;
		[_shuffledPages removeObjectAtIndex:i];
		NSUInteger const c = current ? [_shuffledPages indexOfObjectIdenticalTo:current] : NSNotFound;
		[_shuffledPages insertObject:page atIndex:c == NSNotFound ? 0 : c + 1];
	}
}
- (NSUInteger)shuffledIndexOfPage:(PGNode *)node
{
	if(!node) return NSNotFound;
	[self _updateShuffledPagesAfter:node];
	return [_shuffledPages indexOfObjectIdenticalTo:node];
}
- (PGNode *)shuffledPageFirst:(BOOL)first passingTest:(BOOL (^)(PGNode *node))test
{
	[self _updateShuffledPagesAfter:nil];
	if(first) {
		for(PGNode *const page in _shuffledPages) if([self _isShownPage:page passingTest:test]) return page;
		return [self _loadRandomDeferredContainerPassingTest:test] ? [self shuffledPageFirst:YES passingTest:test] : nil;
	}
	//	the last page of the list so far (not loading every folder and archive)
	for(PGNode *const page in _shuffledPages.reverseObjectEnumerator) if([self _isShownPage:page passingTest:test]) return page;
	return nil;
}

//	MARK: -	2026/10/28 added: changes to the files that can be undone

- (NSUndoManager *)undoManager
{
	if(!_undoManager) _undoManager = [NSUndoManager new];
	return _undoManager;
}
- (void)moveNodesToTrash:(NSArray<PGNode *> *)nodes
{
	//	2026/11/02 the nodes are removed first so that the next image is shown
	//	at once; moving the files to the Trash can take a while (eg, on network
	//	volumes) and is done on a background queue. A file that couldn't be
	//	moved is shown again by rescanning its folder
	NSMutableDictionary<NSURL *, PGNode *> *const parents = [NSMutableDictionary dictionary];
	NSMutableArray<NSURL *> *const URLs = [NSMutableArray array];
	NSMutableArray<PGNode *> *const trashable = [NSMutableArray array];
	for(PGNode *const node in nodes) {
		PGResourceIdentifier *const ident = node.identifier;
		NSURL *const URL = ident.isFileIdentifier ? ident.URL : nil;
		if(!URL) continue;
		[URLs addObject:URL];
		[trashable addObject:node];
		if(node.parentNode) parents[URL] = node.parentNode;
	}
	if(!URLs.count) return NSBeep();
	for(PGNode *const node in trashable) [node removeFromDocument];

	static dispatch_queue_t queue = nil;	//	serial, so that the files are moved in order
	static dispatch_once_t once;
	dispatch_once(&once, ^{ queue = dispatch_queue_create("PGDocument.trash", DISPATCH_QUEUE_SERIAL); });
	dispatch_async(queue, ^{
		NSFileManager *const fileManager = [NSFileManager new];
		NSMutableDictionary<NSURL *, NSURL *> *const trashURLs = [NSMutableDictionary dictionary];
		for(NSURL *const URL in URLs) {
			NSURL *trashURL = nil;
			if([fileManager trashItemAtURL:URL resultingItemURL:&trashURL error:NULL] && trashURL) trashURLs[URL] = trashURL;
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			if(trashURLs.count < URLs.count) {
				//	the folder is rescanned and the first such image is shown again
				NSBeep();
				PGNode *failed = nil;
				for(NSURL *const URL in URLs) {
					PGNode *const parent = parents[URL];
					if(trashURLs[URL] || !parent) continue;
					[parent noteFileEventDidOccurDirect:YES];
					PGResourceAdapter *const adapter = parent.resourceAdapter;
					if(!failed && adapter.isContainer) failed = [(PGContainerAdapter *)adapter childForIdentifier:URL.PG_resourceIdentifier];
				}
				if(failed) {
					[self _moveShuffledPages:@[failed] afterPage:self.displayController.activeNode];	//	2026/12/10 added
					[self.displayController activateNode:failed];
				}
			}
			if(!trashURLs.count) return;
			//	the folder of each file is kept so it can be rescanned when it's put back
			NSMutableDictionary<NSURL *, PGNode *> *const trashedParents = [NSMutableDictionary dictionary];
			for(NSURL *const URL in trashURLs) if(parents[URL]) trashedParents[URL] = parents[URL];
			[self.undoManager registerUndoWithTarget:self handler:^(PGDocument *document) {
				[document _putBackTrashedFiles:trashURLs parents:trashedParents];
			}];
			[self.undoManager setActionName:NSLocalizedString(@"Move to Trash", @"Undo action name.")];
		});
	});
}
- (void)_putBackTrashedFiles:(NSDictionary<NSURL *, NSURL *> *)trashURLs parents:(NSDictionary<NSURL *, PGNode *> *)parents
{
	//	a file that has been removed from the Trash, or whose name is taken
	//	again, can't be put back
	NSMutableArray<PGNode *> *const restored = [NSMutableArray array];
	BOOL failed = NO;
	for(NSURL *const URL in trashURLs) {
		if(![NSFileManager.defaultManager moveItemAtURL:trashURLs[URL] toURL:URL error:NULL]) {
			failed = YES;
			continue;
		}
		//	rescans the folder now instead of waiting for its file system event
		PGNode *const parent = parents[URL];
		[parent noteFileEventDidOccurDirect:YES];
		PGResourceAdapter *const adapter = parent.resourceAdapter;
		PGNode *const node = adapter.isContainer ? [(PGContainerAdapter *)adapter childForIdentifier:URL.PG_resourceIdentifier] : nil;
		if(node) [restored addObject:node];
	}
	if(failed) NSBeep();
	if(restored.count) {
		[self.undoManager registerUndoWithTarget:self handler:^(PGDocument *document) {
			[document moveNodesToTrash:restored];
		}];
		[self.undoManager setActionName:NSLocalizedString(@"Move to Trash", @"Undo action name.")];
		[self _moveShuffledPages:restored afterPage:self.displayController.activeNode];	//	2026/12/10 added
		[self.displayController activateNode:restored.firstObject];
	}
}
- (BOOL)setFinderTags:(NSArray<NSString *> *)tags ofNode:(PGNode *)node actionName:(NSString *)actionName
{
	PGResourceIdentifier *const ident = node.identifier;
	NSURL *const URL = ident.isFileIdentifier ? ident.URL : nil;
	if(!URL) return NO;
	NSArray<NSString *> *const previousTags = PGFinderTagsOfURL(URL);
	if(!PGSetFinderTagsOfURL(URL, tags)) return NO;
	[self.undoManager registerUndoWithTarget:self handler:^(PGDocument *document) {
		if(![document setFinderTags:previousTags ofNode:node actionName:actionName]) NSBeep();
	}];
	[self.undoManager setActionName:actionName];
	[node noteFinderTagsDidChange];	//	2026/11/02 was [node.identifier noteFinderTagsDidChange]
	[self noteNodeThumbnailDidChange:node recursively:NO];
	[self.displayController noteFinderTagsDidChangeForNode:node];
	return YES;
}
- (void)openBookmark:(PGBookmark *)aBookmark
{
	[self _setInitialIdentifier:aBookmark.fileIdentifier];
	PGNode *const initialNode = self._initialNode;
	if(PGEqualObjects(initialNode.identifier, aBookmark.fileIdentifier)) {
		_openedBookmark = YES;
		[self.displayController activateNode:initialNode];
		[[PGBookmarkController sharedBookmarkController] removeBookmark:aBookmark];
	} else NSBeep();
}

//	MARK: -

- (void)noteNode:(PGNode *)node willRemoveNodes:(NSArray *)anArray
{
	PGNode *newStoredNode = [_storedNode.resourceAdapter sortedViewableNodeNext:YES afterRemovalOfChildren:anArray fromNode:node];
	if(!newStoredNode) newStoredNode = [_storedNode.resourceAdapter sortedViewableNodeNext:NO afterRemovalOfChildren:anArray fromNode:node];
	if(_storedNode != newStoredNode) {
#if __has_feature(objc_arc)
		_storedNode = newStoredNode;
#else
		[_storedNode release];
		_storedNode = [newStoredNode retain];
#endif
		_storedOffset = PGRectEdgeMaskToSizeWithMagnitude(PGReadingDirectionAndLocationToRectEdgeMask(self.readingDirection, PGHomeLocation), CGFLOAT_MAX);
	}
	[self PG_postNotificationName:PGDocumentWillRemoveNodesNotification userInfo:@{PGDocumentNodeKey: node, PGDocumentRemovedChildrenKey: anArray}];
}
- (void)noteSortedChildrenDidChange
{
	_shuffledPagesChanged = YES;	//	2026/12/10 added
	if(self.processingNodes) {
		_sortedChildrenChanged = YES;
		return;
	}
	//	2026/12/16 the pages are added to the Page menu when it opens (-menuNeedsUpdate:)
	[self PG_postNotificationName:PGDocumentSortedNodesDidChangeNotification];
}
- (void)noteNodeIsViewableDidChange:(PGNode *)node
{
	_shuffledPagesChanged = YES;	//	2026/12/10 added (eg, a folder or archive is viewable while it's loading)
	if(_node) [self PG_postNotificationName:PGDocumentNodeIsViewableDidChangeNotification userInfo:@{PGDocumentNodeKey: node}];
}
- (void)noteNodeThumbnailDidChange:(PGNode *)node recursively:(BOOL)flag
{
	if(node) [self PG_postNotificationName:PGDocumentNodeThumbnailDidChangeNotification userInfo:@{PGDocumentNodeKey: node, PGDocumentUpdateRecursivelyKey: @(flag)}];
}
- (void)noteNodeDisplayNameDidChange:(PGNode *)node
{
	if(!_node) return;
	if(self.node == node) [self.displayController synchronizeWindowTitleWithDocumentName];
	[self PG_postNotificationName:PGDocumentNodeDisplayNameDidChangeNotification userInfo:@{PGDocumentNodeKey: node}];
}
- (void)noteNodeDidCache:(PGNode *)node
{
	if(!_node) return;
	[_cachedNodes removeObjectIdenticalTo:node];
	[_cachedNodes insertObject:node atIndex:0];
	while(_cachedNodes.count > PGDocumentMaxCachedNodes) {
		[_cachedNodes.lastObject.resourceAdapter clearCache];
		[_cachedNodes removeLastObject];
	}
}
- (void)addOperation:(NSOperation *)operation
{
	[_operationQueue addOperation:operation];
}

//	MARK: -

- (void)identifierIconDidChange:(NSNotification *)aNotif
{
	[self.displayController synchronizeWindowTitleWithDocumentName];
}
- (void)subscriptionEventDidOccur:(NSNotification *)aNotif
{
	NSParameterAssert(aNotif);
	NSDictionary *const userInfo = aNotif.userInfo;
	NSString *const path = userInfo[PGSubscriptionPathKey];
	NSUInteger const flags = [userInfo[PGSubscriptionRootFlagsKey] unsignedIntegerValue];
	BOOL const isDeleteOrRevoke = !!(flags & (NOTE_DELETE | NOTE_REVOKE));
	PGResourceIdentifier *const ident = isDeleteOrRevoke ? nil : [path PG_fileURL].PG_resourceIdentifier;
	//	NB: if the identifier is a PGAliasIdentifier instance, the call to
	//	-isEqual: will update the internal bookmark and trigger the posting
	//	of a PGDisplayableIdentifierDisplayNameDidChangeNotification to
	//	-[PGDocumentController recentDocumentIdentifierDidChange:]
	BOOL const isEventForRootNode = ident ? [_rootIdentifier isEqual:ident] :
		[[NSURL fileURLWithPath:path] isEqual:[_rootIdentifier URLByFollowingAliases:NO]];

	if(isDeleteOrRevoke) {
		//	if the root node represents the deleted object then this
		//	document must be removed from the Open Recent sub-menu;
		//	do this by passing YES to -_closeWithFileSystemObjectDeleted:
		return [self _closeWithFileSystemObjectDeleted:isEventForRootNode];
	}

	//	if the root node represents the moved/renamed file/folder then
	//	update the represented document in NSDocument; this will then
	//	update the title bar's document icon and command-clicking
	//	the title bar will display the file/folder's new location/name
	if(isEventForRootNode) {
		[_displayController synchronizeWindowTitleWithDocumentName];
		return;	//	no children need updating so exit now
	}

	PGNode *const node = [self.node.resourceAdapter nodeForIdentifier:ident];
	if(node)
		[node noteFileEventDidOccurDirect:YES];
}

//	MARK: - PGDocument(Private)

- (PGNode *)_initialNode
{
	__block PGNode *node = [self.node.resourceAdapter nodeForIdentifier:_initialIdentifier];
	//	2026/10/28 eg, the first page is in an archive, which isn't loaded yet
	if(!node) [PGResourceAdapter performLoadingDeferredContainers:^{
		node = [self.node.resourceAdapter sortedViewableNodeFirst:YES];
	}];
	return node;
}
- (void)_setInitialIdentifier:(PGResourceIdentifier *)ident
{
	if(ident == _initialIdentifier) return;
	NSAssert([ident isKindOfClass:PGDisplayableIdentifier.class], @"");
#if __has_feature(objc_arc)
	_initialIdentifier = (PGDisplayableIdentifier *)ident;
#else
	[_initialIdentifier release];
	_initialIdentifier = (PGDisplayableIdentifier *)[ident retain];
#endif
}
- (void)_closeWithFileSystemObjectDeleted:(BOOL)deleted
{	//	2023/10/31
	PGDocumentController *dc = [PGDocumentController sharedDocumentController];
	if(deleted)
		[dc noteDeletedRecentDocument:self];
	else
		[dc noteNewRecentDocument:self];
	[self setDisplayController:nil];
	[dc removeDocument:self];
}

//	MARK: - <NSMenuDelegate>

//	2026/12/16 added: with many pages, building the whole Page menu made it very slow
//	to open, so it lists only the pages around the current one when there are more.
static NSUInteger const PGPageMenuPagesAround = 15;

- (PGNode *)_pageMenuPageAfter:(PGNode *)node forward:(BOOL)forward
{
	if(self.shufflesAllPages) return [self shuffledPageAfter:node forward:forward passingTest:nil loadingContainers:NO];
	return [node.resourceAdapter sortedViewableNodeNext:forward];
}
- (void)menuNeedsUpdate:(NSMenu *)menu
{
	if(menu != _pageMenu) return;
	NSInteger const numberOfOtherItems = [PGDocumentController sharedDocumentController].defaultPageMenu.numberOfItems;
	while(_pageMenu.numberOfItems > numberOfOtherItems) [_pageMenu removeItemAtIndex:numberOfOtherItems];

	PGNode *current = self.displayController.activeNode;
	if(!current.isViewable) current = nil;
	NSMutableArray<PGNode *> *const pages = [NSMutableArray array];
	__block BOOL moreBefore = NO, moreAfter = NO;
	if(current) [PGResourceAdapter performWithoutLoadingDeferredContainers:^{
		[pages addObject:current];
		PGNode *node = current;
		for(NSUInteger i = 0; (node = [self _pageMenuPageAfter:node forward:NO]); i++) {
			if(i == PGPageMenuPagesAround) { moreBefore = YES; break; }
			[pages insertObject:node atIndex:0];
		}
		node = current;
		for(NSUInteger i = 0; (node = [self _pageMenuPageAfter:node forward:YES]); i++) {
			if(i == PGPageMenuPagesAround) { moreAfter = YES; break; }
			[pages addObject:node];
		}
	}];

	if(!moreBefore && !moreAfter) {
		//	all the pages fit: the whole tree, as before
		[self.node addToMenu:_pageMenu flatten:YES];
	} else {
		NSUInteger const count = self.node.resourceAdapter.viewableNodeCount;
		NSString *const title = [NSString stringWithFormat:NSLocalizedString(@"Partial Page List: %lu of %lu Pages", @"Page menu header when it lists only the pages around the current one."), (unsigned long)pages.count, (unsigned long)count];
		[_pageMenu addItem:[NSMenuItem sectionHeaderWithTitle:title]];
		if(moreBefore) [_pageMenu addItem:[self _pageMenuNoteItem:NSLocalizedString(@"⋯ earlier pages not listed", @"Page menu, partial list.")]];
		PGNode *parent = nil;
		for(PGNode *const page in pages) {
			if(page.parentNode != parent) {
				parent = page.parentNode;
				//	the folder or archive, since pages from several can be listed
				if(parent && parent != self.node) [_pageMenu addItem:[NSMenuItem sectionHeaderWithTitle:parent.identifier.displayName ?: @""]];
			}
			NSMenuItem *const item = page.menuItem;
			[item PG_removeFromMenu];
			[_pageMenu addItem:item];
		}
		if(moreAfter) [_pageMenu addItem:[self _pageMenuNoteItem:NSLocalizedString(@"⋯ later pages not listed", @"Page menu, partial list.")]];
	}
	if(_pageMenu.numberOfItems > numberOfOtherItems) [_pageMenu insertItem:[NSMenuItem separatorItem] atIndex:numberOfOtherItems];
}
- (NSMenuItem *)_pageMenuNoteItem:(NSString *)title
{
	NSMenuItem *const item = [[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""];
	item.enabled = NO;
	return item;
}
- (void)menuWillOpen:(NSMenu *)menu
{
	[PGNodeMenuDelegate() menuWillOpen:menu];	//	Finder tags
}

//	MARK: - PGPrefObject

- (void)setShowsInfo:(BOOL)flag
{
	super.showsInfo = flag;
	[[PGPrefObject globalPrefObject] setShowsInfo:flag];
}
- (void)setShowsThumbnails:(BOOL)flag
{
	super.showsThumbnails = flag;
	[[PGPrefObject globalPrefObject] setShowsThumbnails:flag];
}
- (void)setReadingDirection:(PGReadingDirection)aDirection
{
	super.readingDirection = aDirection;
	[[PGPrefObject globalPrefObject] setReadingDirection:aDirection];
}
- (void)setImageScaleMode:(PGImageScaleMode)aMode
{
	super.imageScaleMode = aMode;
	[[PGPrefObject globalPrefObject] setImageScaleMode:aMode];
}
- (void)setImageScaleFactor:(CGFloat)factor animate:(BOOL)flag
{
	[super setImageScaleFactor:factor animate:flag];
	[[PGPrefObject globalPrefObject] setImageScaleFactor:factor animate:flag];
}
- (void)setAnimatesImages:(BOOL)flag
{
	super.animatesImages = flag;
	[[PGPrefObject globalPrefObject] setAnimatesImages:flag];
}
- (void)setSortOrder:(PGSortOrder)anOrder
{
	if(self.sortOrder != anOrder) {
		BOOL const wasShufflingAll = self.shufflesAllPages;	//	2026/12/10 added
		super.sortOrder = anOrder;
		if(self.shufflesAllPages && !wasShufflingAll) [self reshufflePagesStartingWith:self.displayController.activeNode];
		else if(!self.shufflesAllPages) _shuffledPages = nil;
		[self.node noteSortOrderDidChange];
		[self noteSortedChildrenDidChange];
	}
	[[PGPrefObject globalPrefObject] setSortOrder:anOrder];
}
- (void)setTimerInterval:(NSTimeInterval)interval
{
	super.timerInterval = interval;
	[[PGPrefObject globalPrefObject] setTimerInterval:interval];
}
- (void)setBaseOrientation:(PGOrientation)anOrientation
{
	super.baseOrientation = anOrientation;
	[[PGPrefObject globalPrefObject] setBaseOrientation:anOrientation];
}

//	MARK: - NSObject

- (instancetype)init
{
	if((self = [super init])) {
		_pageMenu = [[PGDocumentController sharedDocumentController].defaultPageMenu copy];
		[_pageMenu addItem:[NSMenuItem separatorItem]];
		_pageMenu.delegate = self;	//	2026/12/16 was PGNodeMenuDelegate() (2026/11/02 added: Finder tags)
		_cachedNodes = [NSMutableArray new];
		_operationQueue = [[NSOperationQueue alloc] init];
		_operationQueue.maxConcurrentOperationCount = 2; // Our operations (thumbnail generation) are usually IO-bound, so too much concurrency is detrimental to performance.
		_activity = [[PGActivity alloc] initWithOwner:self];
		_activity.parentActivity = [PGActivity applicationActivity];
	}
	return self;
}
- (void)dealloc
{
	[self PG_removeObserver];
	[_node.resourceAdapter.activity cancel:self];
	[_node detachFromTree];
	[_operationQueue cancelAllOperations];
	[_activity invalidate];

#if !__has_feature(objc_arc)
	[_rootIdentifier release];
	[_node release];
	[_subscription release];
	[_cachedNodes release];
	[_operationQueue release];
	[_storedNode release];
	[_storedImageView release];
	[_storedQuery release];
	[_initialIdentifier release];
	[_displayController release];
	[_pageMenu release];
	[_activity release];
	[super dealloc];
#endif
}

//	MARK: - <PGActivityOwner>

- (PGActivity *)activity
{
#if __has_feature(objc_arc)
	return _activity;
#else
	return [[_activity retain] autorelease];
#endif
}
- (NSString *)descriptionForActivity:(PGActivity *)activity
{
	return self.node.identifier.displayName;
}

//	MARK: - <PGNodeParent>

- (PGDocument *)document
{
	return self;
}
- (PGContainerAdapter *)containerAdapter
{
	return nil;
}

@end
