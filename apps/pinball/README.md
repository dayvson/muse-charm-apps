# Pinball

A retro 90s pinball table built for the round screen: the whole
table is one big circle. Lua source: `pinball.lua`. Gadget id
`pinball`.

## How to play

- The ball waits in the plunger lane on the right. Tap to launch
  it up the lane and around the orbit rail.
- Tap and hold to flip: BOTH flippers fire together, on any tap,
  anywhere. Release and they fall back.
- Three balls per game. Your best score is kept in the app store.
- A ball that sneaks back into the plunger lane and settles there
  is auto-plunged back into play.
- Hold still for 1.5 seconds to leave the game.

## Scoring

- Pop bumpers (pink, blue, yellow): 100 each, with a flash and a
  hard kick.
- Slingshots above the flippers: 50, and they kick back.
- Rollovers P, I, N along the top arc: 250 each. Light all three
  for a 5,000 bonus, then they reset.
- Wall target (the bullseye on the left): 150.
- Rubber posts on the orbit's left descent: 10, and they deflect
  a wall-hugging ball into the bumper field.

## The table

One native 466x466 canvas in partial mode with cover-based
drawing, the same pattern as Paddle Ball: the playfield is
painted once, then each frame repaints only the patches the
ball and flippers vacated and repairs any static a patch
touched. The background (purple gradient bands with a magenta
glow, speckle stars, the wood-plank plunger lane) is a pure
function of position, so any patch of it can be repainted
exactly. Physics runs on elapsed time in substeps of at most
4 ms: gravity, a circular wall with a drain gap at the bottom,
capsule collisions for the chrome rails, guides and slingshot
faces, kick-out bumpers, and flippers modelled as rotating
segments whose surface velocity at the contact point is what
launches the ball. The steel ball is drawn with a rim, a body
and a specular dot over a soft shadow; the bumpers are layered
skirt, body, cap and sheen; the flippers are cream bats with
red rubber edges on chrome hubs.

Sounds from the gadget's effects: powerup on the launch, coin
on bumpers, rollovers and the target, a hit on slingshots and
hard flipper contact, ticks on the walls and posts, an
explosion when a ball drains and the lose stinger at game over.

## Icon

The launcher icon is drawn at start-up with app.icon: the
three bumpers and a steel ball over two flipper bats inside a
chrome ring, on a 96x96 canvas.
