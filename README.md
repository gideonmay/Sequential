# Sequential 2.7.0 (2026-10-29), a fork of chuchusoft's Sequential 2.6.0

Sequential is an image and comic viewer for macOS. It can display images
in folders, PDF files, and archives of these formats: ZIP CBZ RAR CBR 7z.

This is a modernized build of Sequential for Intel and Apple Silicon Macs
running 10.14 (Intel) or 11.4 (Apple Silicon) or later.

This version contains bug fixes and some feature improvements such as the
ability to go to a specific page number, the ability to invert the
colors displayed (useful for reading text-based PDF documents in Dark
Mode), and the ability to reset the displayed image's free rotation.

To see the release notes for this version, please read the
[History](History.txt) file.

There will probably not be any further changes or improvements to this
program because of limited free time and no strong desire to improve the
program any further.

There are parts of the application which probably won’t work properly
(HTML URLs may not display correctly) and it may have bugs and crashes.
Caveat emptor. For folders, PDFs and archives, the application works well.

The codebase (and its dependencies) have been updated to build with Xcode
14.2. Sequential is now built as an Universal app and has been tested on
macOS 10.14.5 (on an Intel Mac) and macOS 12.7.6 (on an Apple Silicon Mac).




## About this fork

This fork builds with Xcode 27 against the macOS 27 SDK and requires
macOS 27 or later. Changes compared to chuchusoft's 2.6.0:

- builds with Xcode 27; compiler warnings (mostly API deprecations) are no
  longer treated as errors
- the XADMaster and UniversalDetector dependencies are included in the
  `Dependencies` folder so the repository builds on its own
- View > Transition: 31 animated page transitions (Core Animation and
  Core Image, eg, Fade, Push, Cube, Page Curl, Ripple, Swirl, Mosaic, Rain)
  and Random, at Fast, Normal or Slow speed, played on every page turn,
  including the Timer slideshow
- View > Background: Ambient (a blurred copy of the image around it),
  Black or the Settings color
- folder depth: choose how many levels of subfolders are included when
  viewing a folder, from Top Level Only to All Subfolders, in the
  File > Open panel, in View > Folder Depth (rescans the open folder) and
  in Settings > Navigation
- folders can be chosen in the File > Open panel again
- File > Tags: Control-1 to Control-7 add or remove a Finder tag (Red,
  Orange, Yellow, Green, Blue, Purple, Gray) of the current image (of
  the archive when the image is in one), Control-0 removes all its tags;
  the info bubble, the thumbnails and the Page menu show the tags as
  colored dots
- the Delete key above the arrow keys (forward delete) moves the current
  image to the Trash and shows the next one
- View > Tag Filter: show only images with a Finder tag (the pages of an
  archive have its tags); also for First/Last and Page Up/Page Down
- Edit > Undo for Move to Trash and tag changes
- View > Two Pages Side by Side (P) for comics
- View > Transition > Ken Burns Effect in Slideshows
- videos (MP4, MOV, ...) in folders are played, also in the slideshow
- folders on network volumes open much faster; archives in a folder are
  only opened when they're needed; the first image of a folder of archives is
  shown much sooner, and ZIP/CBZ archives open faster on slow volumes;
  subfolders and archives are loaded in the background, so the page count
  grows to the total
- the Page menu lists only the 15 pages before and after the current page
  when there are more than 31 (marked "Partial Page List"), so it opens at
  once with thousands of pages
- the next image is read ahead while a page is shown, so page turns and
  slideshows don't wait for slow volumes
- View > Sort > Shuffle Folders and Archives (Control-Command-0): the folders
  and archives in a random order, the pages inside each one in order
- View > Sort > Shuffle All Pages (Command-Option-0): all the pages in one
  random order, across folders and archives (Shuffle keeps each archive's
  pages together)
- Page Down and Page Up go to the next and previous folder or archive
- File > Open Tagged (Command-Option-O) shows the files, folders and
  archives in a folder that have a Finder tag (eg, "Set of the Day"); from
  the command line: `Scripts/sequential-tag "Set of the Day" /Volumes/Comics` shows every
  file, folder and archive in a folder that has a Finder tag (found with
  Spotlight, or by reading the tags when the volume isn't indexed): it makes a
  folder of symbolic links, named "<folder> - <name>", and opens it; a tagged
  folder with tagged items in it shows only those (`-a`: everything). Symbolic
  links in folders are followed: Move to Trash, tags and Show in Finder act on
  the file they point to
- the Keyboard Shortcuts help page lists all shortcuts; Help > Sequential
  Manual explains opening, loading, reading, slideshows, tags, Open Tagged,
  managing files and the sequential-tag command line tool; the same manual,
  with the keyboard shortcuts, is in [docs/Sequential Manual.pdf](docs/Sequential%20Manual.pdf)
  to read offline, with a table of contents, an index, bookmarks and links (made with `swift Scripts/make-manual-pdf.swift`)
- fixed a crash when pressing a key whose menu shortcut has no target




## Source code

This fork is at <https://github.com/gideonmay/Sequential>.

The modernized Sequential source code is at <https://github.com/chuchusoft/Sequential>.

The original Sequential source code is at <https://github.com/btrask/Sequential>.





## Building instructions

Requires Xcode 27 or later. The XADMaster and UniversalDetector
dependencies are in the `Dependencies` folder and are built automatically
as part of the Sequential project.

- clone the repository (or decompress the source archive into a folder)
- open the Sequential.xcodeproj project in Xcode
- select the Sequential build scheme
- use the Product -> Build command

To build from the command line and install the app into /Applications:

% cd Sequential
% xcodebuild -project Sequential.xcodeproj -scheme Sequential -configuration Release -derivedDataPath DerivedData build
% ditto DerivedData/Build/Products/Release/Sequential.app /Applications/Sequential.app

The app is ad-hoc signed, which is enough to run it on the Mac it was
built on.





## Distribution instructions

- update the History file

- to create the source backup archive:

% cd ~/folder_containing_sequential_sources
% tar -c -v -J -H -f Sequential.src.2021-08-04.15.27.00.tar.xz --exclude=xcuserdata --exclude=.DS_Store --exclude=.git  --exclude=.gitignore --exclude=.gitattributes --exclude=Sequential/docs --exclude=Sequential/DerivedData --exclude=Sequential/Dependencies/XADMaster/Windows Sequential

- to distribute the built app:

[1] select Product -> Archive in Xcode then copy the archive to a staging folder, eg,
    ~/Sequential_staging

[2] move the .app bundle to the staging folder:

% mv ~/Sequential_staging/Sequential\ 2021-08-04\ 15.27.00.xcarchive/Products/Applications ~/Sequential_staging

[3] copy the "HOWTO remove the Sequential application from quarantine.rtfd" and
    "Remove quarantine attribute.applescript" files from the distribution folder
    (inside the "Sequential" source folder) to the staging folder

[4] remove Finder .DS_Store files:

% find ~/Sequential_staging -name .DS_Store -exec rm -- {} +

[5] rename the staging folder to include the release date/time:

% mv ~/Sequential_staging ~/Sequential\ 2021-08-04\ 15.27.00

[6] create an archive of the renamed staging folder:

% tar -c -v -J -H -f ~/Sequential.app.2021-08-04.15.27.00.tar.xz ~/Sequential\ 2021-08-04\ 15.27.00
 
[7] upload or distribute the .tar.xz files (app and src)
