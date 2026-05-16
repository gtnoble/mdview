# Image Rendering Test

This file exercises all three image rendering paths: standalone block images
with captions, inline images mixed with text, and graceful fallback for images
that cannot be loaded.

---

## Standalone image with alt-text caption

The paragraph below contains only a single image inline, so it should be
rendered as a full-width block image with the alt text shown as an italic
caption underneath.

![A 320×180 gradient with diagonal white stripes and a white border](test.png)

---

## Standalone image — no alt text (no caption)

When the alt text is empty the image is still rendered as a block, but no
caption line appears below it.

![](test.png)

---

## Inline image mixed with text

The colourful circle icon should appear inline, scaled to the line height, right
between the words: here is the icon ![colour wheel icon](icon.png) sitting next
to ordinary text. The line spacing should accommodate it without overlapping the
lines above or below.

A second sentence to show that wrapping continues normally after the inline
image and the paragraph flows to its natural width.

---

## Multiple inline images in one paragraph

Left icon ![colour wheel icon](icon.png) — some text in the middle — right
icon ![colour wheel icon](icon.png). Both icons should sit on the baseline and
the text should wrap correctly at the window edges.

---

## Inline image inside emphasis and a link

This sentence has **bold text with an inline icon ![colour wheel icon](icon.png)
inside it** and also *italic with an icon ![colour wheel icon](icon.png) inside*.
Formatting should not be disturbed by the presence of the image placeholders.

---

## Standalone image that cannot be loaded (fallback)

The paragraph below references a file that does not exist. The renderer should
display a grey placeholder rectangle with the alt text shown inside it, and a
caption below.

![This image file is missing](no_such_file.png)

---

## Standalone image: URL (skipped gracefully)

HTTP URLs are not fetched; the placeholder should appear.

![Remote image — not fetched](https://example.com/image.png)

---

## Image inside a blockquote

> Here is a blockquote that contains a standalone image.
>
> ![Gradient inside a blockquote](test.png)
>
> And text continues after the image.

---

## Image in a list item

- First item with text only.
- Second item with a standalone image:

  ![Gradient in a list](test.png)

- Third item with an inline icon ![colour wheel icon](icon.png) in the text.

---

## Image in a table cell

| Column A | Column B |
|----------|----------|
| Plain text | Text with icon ![colour wheel icon](icon.png) inline |
| Another row | More text |

---

*End of image rendering test.*
