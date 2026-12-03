# Release notes

User-facing notes for changes merged since the last release (26.11.29 build 1).

Release notes are tracked in `portable/docs/releases/`. Prepare the next release
with `./portable/cut-release.sh --prepare-only ["summary"]`; publish the
validated metadata from master with `./portable/cut-release.sh --publish`.

How to write them: [docs/RELEASE-NOTES.md](../../../../docs/RELEASE-NOTES.md). Only list what someone on the last
published release will notice; never a fix for a bug that was never released.

## Next release

- Drawing on large photos keeps up with the pointer.
- Pens, brushes, arrows and shapes start at a size you can see on large photos.
- Arrows and pen lines follow the size you choose.

### Annotate

- Drawing on large photos keeps up with the pointer, also with the Layers panel open and with large brushes. A line
  started a moment after the last one no longer appears seconds late.
- Sizes follow the picture: on a large photo every tool starts at a size you can see, and a size you choose stays the
  same share of any picture (60 px on a 50-megapixel photo is 28 px on a 12-megapixel one). On PDFs sizes stay in
  points. Brush, pencil, eraser and shape outline sizes you set before this update start again from the new defaults.
- Thin, Medium and Thick for pen lines and arrows suit the photo: on a 50-megapixel photo they are 13, 26 and 52 px.
  Pen lines and arrows start at Medium.
- Pen lines and arrows draw at the width set in Size, on pictures and PDFs, and an arrow's head grows with its line.
  With a pen line or arrow selected, changing Size changes it.
