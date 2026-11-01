# Modular 3D avatar asset contract

The student site loads these assets only after the student opens **Achievements & avatars**.

## Required files

```
assets/avatars/
  explorer/character.glb
  scientist/character.glb
  guardian/character.glb
  enchanter/character.glb
```

Each file is a single rigged GLB for that character. It contains the base body, one shared armature, and interchangeable outfit groups. Do not export four complete characters per tier.

## Required node names

- `outfit_base` (optional starter outfit)
- `outfit_bronze`
- `outfit_silver`
- `outfit_gold`
- `outfit_elite`

Each outfit group contains the relevant skinned clothing, armour, headwear and accessories, all bound to the same armature as the base body. Only one outfit group is visible at a time. Keep the head/body mesh outside tier groups unless the tier intentionally changes it.

An optional idle animation should be named `Idle`. The viewer plays the first animation if no Idle clip exists.

## Character art direction

- **Explorer:** stylised 18th-century sailor / sea captain; tricorne or period naval hat, long naval coat, sash, boots, compass or cutlass. Bronze through Elite should visibly change garments and equipment.
- **Scientist:** eccentric mad scientist; expressive hair, goggles, layered lab coat, gloves, scientific tools and distinctive apparatus.
- **Guardian:** heroic armoured knight; helmet, articulated plate armour, sword and shield; tier upgrades must visibly change armour silhouette and ornamentation.
- **Enchanter:** fantasy wizard; robes, layered fabrics, hat/hood, staff or wand, magical accessories and restrained emissive accents.

All four should share one stylised premium game-art direction, readable silhouettes, appealing proportions and clean topology. Avoid realistic gore or frightening imagery.

## Performance / delivery targets

- GLB, glTF 2.0.
- Prefer Meshopt geometry compression; Draco is supported.
- Prefer KTX2/Basis textures; the viewer initialises the KTX2 transcoder on demand.
- Aim for 8–15 MB per character, maximum 20 MB each.
- 1K textures by default; reserve 2K for a small number of hero materials.
- Keep draw calls and material count low; atlas materials where possible.
- Include LODs if the source pipeline supports them.
- Test the model in a browser with Three.js before delivery.
- Ensure outfit groups are skinned to the exact same bone names and hierarchy.
- Keep model origin centred at the feet, upright on +Y, facing +Z.
- Use a sensible human scale (approximately 1.7–2.0 units tall).

## Licensing and provenance

Use original commissioned or generated assets, or assets whose licence explicitly permits commercial use and modification. Record the creator, source, licence and any attribution requirement before adding a model to the site. Do not use reference artwork as a texture or copy protected character designs.
