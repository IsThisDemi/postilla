#set page(paper: "a4", margin: (x: 2cm, y: 2.2cm), numbering: "1")
#set text(font: "New Computer Modern", size: 11pt, lang: "en")
#set par(justify: true, leading: 0.62em)
#set heading(numbering: "1.1")

#let accent = rgb("#1e4e79")
#show heading.where(level: 1): it => block(above: 1.4em, below: 0.8em,
  text(size: 15pt, fill: accent, weight: 700, it))

#let box-note(title, body) = block(width: 100%, inset: 9pt, radius: 4pt,
  fill: rgb("#eef4fa"), stroke: (left: 2.5pt + accent))[
  #text(weight: 700, fill: accent)[#title] #body
]

#align(center)[
  #text(size: 20pt, weight: 700, fill: accent)[Numerical Methods]
  #v(-0.4em)
  #text(size: 12pt, style: "italic")[Study notes on root finding and convergence]
]
#v(1em)

= Fixed-point iteration

Many equations $f(x) = 0$ can be rewritten as $x = g(x)$. Starting from a guess
$x_0$, we repeat
$ x_(k+1) = g(x_k), quad k = 0, 1, 2, dots $
and hope that the sequence settles on a fixed point $x^*$ with $g(x^*) = x^*$.

The key idea is that the iteration converges when $g$ pulls points closer
together. If $|g'(x)| <= L < 1$ near the fixed point, every step shrinks the
error by at least a factor $L$.

#box-note[Contraction theorem.][If $g$ maps a closed interval into itself and is a
contraction with constant $L < 1$, then it has exactly one fixed point there,
and the iteration converges to it from any starting point in the interval.]

The error after $k$ steps is bounded by
$ |x_k - x^*| <= L^k / (1 - L) |x_1 - x_0|, $
which tells you in advance how many steps you need for a given accuracy.

= Newton's method

Newton's method replaces $f$ with its tangent line at the current point and
takes the zero of the tangent as the next guess:
$ x_(k+1) = x_k - f(x_k) / (f'(x_k)). $

Geometrically, you follow the tangent down to the axis. Near a simple root the
method converges quadratically: the number of correct digits roughly doubles
at every step.

#box-note[Quadratic convergence.][If $f(x^*) = 0$, $f'(x^*) != 0$ and $f''$ is
continuous, then for $x_0$ close enough to $x^*$
$ lim_(k -> oo) (x_(k+1) - x^*) / (x_k - x^*)^2 = f''(x^*) / (2 f'(x^*)). $]

== When Newton fails

The method needs a good starting point. Far from the root the tangent can send
the next guess anywhere, and at a multiple root the convergence drops to linear.
A common fix is to start with a few steps of bisection and switch to Newton
once the interval is small.

== Comparison

#table(columns: (auto, 1fr, 1fr), inset: 6pt, stroke: 0.5pt + luma(180),
  [*Method*], [*Convergence*], [*Cost per step*],
  [Bisection], [linear, factor 1/2], [one evaluation of $f$],
  [Fixed point], [linear, factor $L$], [one evaluation of $g$],
  [Newton], [quadratic], [$f$ and $f'$],
  [Secant], [order $approx 1.618$], [one evaluation of $f$],
)

= Stopping criteria

In practice we stop when two consecutive iterates are close,
$|x_(k+1) - x_k| < epsilon$, or when the residual $|f(x_k)|$ is small. Neither
test alone is safe: a flat function can have a tiny residual far from the root,
and a slowly converging sequence can take tiny steps without being close.

Always combine a tolerance on the step with a maximum number of iterations, so
the program stops even when the method does not converge.
