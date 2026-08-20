.pragma library

// Two-letter labels: each cell is a row letter combined with a column letter.
// Row letters default to the home-row keys (A, S, D, F, …), column letters to
// the top-row keys (Q, W, E, …), so the first cell is always "AQ", the next
// "AW", etc. Both sets are overridable from config.json.
var DEFAULT_ROWS = "ASDFGHJK"
var DEFAULT_COLS = "QWERTYUI"
var defaultLabels = [ generate(8, 8), generate(4, 4), generate(2, 2) ]

// Single-letter labels A, B, C, … (max 26 cells; longer grids fall back to two-letter).
function single(count) {
  var alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  var out = []
  for (var i = 0; i < Math.min(count, 26); i++) out.push(alpha.charAt(i))
  return out
}

function generate(cols, rows, rowLetters, colLetters) {
  rowLetters = rowLetters || DEFAULT_ROWS
  colLetters = colLetters || DEFAULT_COLS
  var alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  var out = []
  for (var i = 0; i < cols * rows; i++) {
    var r = Math.floor(i / cols), c = i % cols
    if (r < rowLetters.length && c < colLetters.length) {
      out.push(rowLetters.charAt(r) + colLetters.charAt(c))
    } else {
      // Letter sets ran out; fall back to positional two-letter labels (AA, AB, …).
      out.push(alpha.charAt(Math.floor(i / 26)) + alpha.charAt(i % 26))
    }
  }
  return out
}
