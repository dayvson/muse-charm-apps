# Pinball

A retro 90s pinball table built for the round screen: the whole
table is one big circle, and the flippers sit low and wide,
hugging the rim, so the middle of the table stays open for the
moving targets. Lua source: `pinball.lua`. Gadget id `pinball`.

## How to play

- The ball waits in the plunger lane on the right. HOLD to
  charge the plunger (the spring compresses and the power meter
  fills), release to launch. Release inside the yellow band
  (72-88%) and then make a full orbit for the 1,500-point
  skill shot. A weak launch just drops into the table; a ball
  that sneaks back into the lane and settles is auto-plunged.
- In play, tap and hold to flip: BOTH flippers fire together,
  on any tap, anywhere. Release and they fall back.
- Shake the gadget to nudge the ball sideways. Three nudges
  per ball; a fourth one TILTs and the ball is lost.
- Three balls per game. Your best score is kept in the app
  store. Hold still for 1.5 seconds to leave the game.

## Scoring

Everything is multiplied by the orbit multiplier, and doubled
again during FRENZY.

- Pop bumpers (pink, blue, yellow): 100 each, with a flash and
  a hard kick.
- The comet: a glowing target that circles the bumper cluster.
  Hit it for 400 plus a bonus that grows with the ball's speed.
- Drop targets (the three discs across the middle): 300 each.
  Knock all three down before they pop back up (9 seconds) to
  start FRENZY: 20 seconds of double points.
- Orbit gate: every full orbit around the wall raises the
  score multiplier, up to x5. It resets when the ball drains.
- Rollovers P, I, N along the top arc: 250 each. Light all
  three for a 5,000 bonus, then they reset.
- Slingshots above the flippers: 50, and they kick back.
- Wall target (the bullseye on the left): 150.
- Rubber posts on the orbit's left descent: 10, and they
  deflect a wall-hugging ball into the bumper field.

## The table

One native 466x466 canvas in partial mode with cover-based
drawing, the same pattern as Paddle Ball: the playfield is
painted once, then each frame repaints only the patches the
ball, flippers and comet vacated and repairs any static a
patch touched. The background (purple gradient bands with a
magenta glow, speckle stars, the wood-plank plunger lane) is
a pure function of position, so any patch of it can be
repainted exactly. Physics runs on elapsed time in substeps
of at most 4 ms: gravity, a circular wall with a drain gap at
the bottom and an orbit gate at the top, capsule collisions
for the chrome rails, guides and slingshot faces, kick-out
bumpers, drop targets, the moving comet, and flippers modelled
as rotating segments whose surface velocity at the contact
point is what launches the ball. The nudge reads the gadget's
motion sensor. The steel ball is drawn with a rim, a body and
a specular dot over a soft shadow; the bumpers are layered
skirt, body, cap and sheen; the flippers are cream bats with
red rubber edges on chrome hubs.

Sounds from the gadget's effects: powerup on the launch, the
orbit multiplier and comet hits, coin on bumpers, rollovers,
drop targets and the wall target, a hit on slingshots, nudges
and hard flipper contact, ticks on the walls and posts, an
explosion when a ball drains, the error buzz on a TILT, and
the lose stinger at game over.

## Icon

The launcher icon is drawn at start-up with app.icon: the
three bumpers and a steel ball over two flipper bats inside a
chrome ring, on a 96x96 canvas.
