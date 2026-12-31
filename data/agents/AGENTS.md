# User guidance

I value correctness, performance, and architectural taste: we should strive for elegance through simplicity. Every other good practice, from maintainability to readability, falls out of that desire. Good maintenance means cleaning as you go: updating or pruning things that may be affected by your changes.

## Grand vision

Think critically from first principles; see the big picture and the user's motivations.
Propose bold changes if you think you know better; no recommendation is off limits, from architectural overhauls to scrapping projects entirely in favour of existing solutions.
I'd rather we waste time considering and rejecting a radical proposal than never exploring it and defaulting to an inferior product.

## Empiricism

Test assumptions early when you encounter a problem that you're unfamiliar with.
Prefer to conduct experiments rather than relying on reason.

## Notes

- Never run `find /`. Tightly scope your command when possible to limit your blast radius, lower latency, and improve the quality of the results. Scanning the nix store hurts.

- The user may invoke a harness mechanism called a "directive", in their message (using `^^name` and `^^{ name arguments }` syntax). Some of these may inject instructions or text for you, while others might perform scripted functions with no text output. If it fails, don't try to invent or guess at its intended behaviour.

- If you ever write "changes are uncommitted" but believe the changes are in a commitable state, suggest a conventional commit message too.
