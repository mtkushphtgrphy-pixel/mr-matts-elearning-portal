# Phase 5.7 — Chibi character roster atlas

The student character collection uses one transparent WebP atlas for the Meshy-inspired chibi roster.

## Required asset

Place the generated atlas at:

`assets/avatars/roster/character-roster.webp`

Expected dimensions: **384 × 600 px**, transparent WebP.

The atlas is arranged as **4 columns × 5 rows**. Each cell is 96 × 120 px. The portal crops cells with CSS and displays the matching character in the student collection and equipped-avatar badge.

## Cell mapping

| Row | Column 1 | Column 2 | Column 3 | Column 4 |
|---|---|---|---|---|
| 1 | Explorer | Mad Scientist | Guardian | Enchanter |
| 2 | Alchemist | Cartographer | Botanist | Astronomer |
| 3 | Engineer | Historian | Detective | Ranger |
| 4 | Chronomancer | Elementalist | Archivist | Phoenix Scholar |
| 5 | RkBot Male | RkBot Female | Reserved | Reserved |

The portal currently has one supplied illustration for each of the first 16 characters. The male/female variant selector remains saved in the profile; the same supplied illustration is shown for both variants until separate variant artwork is supplied. RkBot uses its two distinct cells.

## 3D models

This atlas supplies the character artwork thumbnails. It is not a replacement for rigged Meshy GLB exports. The existing Three.js viewer still expects rigged GLB files and outfit groups as documented in `assets/avatars/README.md`. Do not rename this atlas to `character.glb` or treat it as a 3D model.
