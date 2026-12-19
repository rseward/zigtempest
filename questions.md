# ZigTempest — Design Questions (v2)

Library: `../zigvectorgames` (vgame). Project scaffolded and building.
Reply inline under each question, or just say "defaults" for all.

## Settled (from your last message — no longer questions)

- **Real 3D projection**: the tube, lanes, enemies, and player are defined
  as 3D wireframe geometry and projected through a perspective camera into
  vgame's 2D design space each frame. No fake-scaling, no flat lanes.
- **Multiple stages**, each with a different playfield shape to defend.
- **Star-field warp transition** between stages.

## 1. Stage shapes and order

Which shapes, in what order, and how many stages? I could not verify the
original 1981 sequence (no internet access from this machine), so I will
not guess it — if you remember it, write it here.

Proposed default sequence (6 stages, then loops faster):
hexagon -> diamond (square rotated 45°) -> circle -> octagon -> approximate elispe polygon -> dual joined elipse polygon .

Answer:

hexagon -> diamond (square rotated 45°) -> circle -> octagon -> approximate elispe polygon -> dual joined elipse polygon .

## 2. Enemies and the center boss

The original had enemies climbing the lanes, enemies moving along the
rings, and a boss/morphing enemy in the center hub that sent out minions.

- Default for v1: lane-climbing enemies + occasional ring-walkers + a
  center hub that pulses and spawns them. Full boss behavior later.
- Should enemies shoot back at the rim, or only damage on contact?
  Default: contact damage only in v1.

Answer:

contact damage and slow intermetent fire which increases in frequency as the player progresses. Pick an initial fire rate and rate of increase
we can tune from play testing.

## 3. Flipper claw

I mentioned a "flipper" (claw that extends down a lane, kills what it
touches, retracts) earlier. I am not certain it was in the original 1981
game — it may be from a later iteration. Shooter-only rim gun is the
safe classic default.

- [x] Shooter only (**default**)
- [ ] Include a flipper claw mechanic

Answer:

Shooter primarily. The alternative weapon in the original was a kill all enemies with limited use. I believe you could use it twice per ship life.

## 4. Controls

- Keyboard only, or also Xbox gamepad (library supports it out of the box)?
  Default: both — ←/→ or A/D to rotate around the rim, Space to fire;
  gamepad left stick + A button.

Answer:

Keyboard and xbox gamepad please.

## 5. Audio and polish

- Sound effects via generated WAV files (laser, explosion, enemy hum,
  star-field warp whoosh), like vecinvaders' `resources/*.wav`?
  Default: yes, generated with a tiny script.
- Particle explosions on kills? Default: yes.

Answer:

Yes to these please.
