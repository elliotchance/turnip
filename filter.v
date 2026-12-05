module main

// The filter language of search:
//
//   field:value     exact match (a partial date such as 2026 is the whole period)
//   field~value     contains
//   field!:value    not an exact match
//   field!~value    doesn't contain
//   field:a..b      inclusive range, where either end can be left out
//   field>value     also >=, < and <=
//   field:          has no value
//   word            contains, in any of the text fields
//
// Terms next to each other must all match. "or", "not" and parentheses can be
// used as well, where "not" binds tightest and "or" loosest. A value that has a
// space or a parenthesis must be in double quotes. Matching ignores case.

enum FieldKind {
	text
	date
	number
	duration
	// short_duration is for the times of tracks, where 5:30 is 5 minutes and 30
	// seconds (it's 5 hours and 30 minutes as a duration).
	short_duration
}

// FilterSchema is what a filter can be used on, such as mixes or tracks.
struct FilterSchema {
	// fields are the fields that can be used in a term.
	fields map[string]FieldKind
	// any_fields are the fields that a word on its own is looked for in.
	any_fields []string
}

// FilterRecord is something that a filter can match.
interface FilterRecord {
	// field returns the text of a field, as it's shown.
	field(name string) string
}

enum TokenKind {
	lpar
	rpar
	key_and
	key_or
	key_not
	term
	word
}

struct Token {
	kind  TokenKind
	field string
	op    string
	value string
}

enum NodeKind {
	all
	and
	or
	not
	term
	word
}

// Filter is a node of a parsed filter.
struct Filter {
	kind     NodeKind
	children []Filter
	// For a word:
	any_fields []string
	// For a term and a word:
	field      string
	field_kind FieldKind
	contains   bool
	negate     bool
	value      string
	// For a range, or an exact date (which is the range of its period). An empty
	// lo or hi (or -1 for numbers) has no limit.
	is_range bool
	lo       string
	hi       string
	lo_n     int = -1
	hi_n     int = -1
	// The limit itself isn't in the range, for > and <.
	lo_exclusive bool
	hi_exclusive bool
}

// parse_filter parses the arguments of search, which are joined with spaces. No
// arguments is a filter that matches everything.
fn parse_filter(args []string, schema FilterSchema) !Filter {
	tokens := lex_filter(args.join(' '), schema)!
	if tokens.len == 0 {
		return Filter{
			kind: .all
		}
	}

	mut p := FilterParser{
		tokens: tokens
		schema: schema
	}
	filter := p.parse_or()!
	if p.pos < tokens.len {
		// Only a ")" can stop the parser before the end.
		return error('unexpected ")"')
	}

	return filter
}

fn lex_filter(input string, schema FilterSchema) ![]Token {
	mut tokens := []Token{}
	mut i := 0
	for i < input.len {
		c := input[i]
		if c.is_space() {
			i++
			continue
		}
		if c == `(` || c == `)` {
			tokens << Token{
				kind: if c == `(` { .lpar } else { .rpar }
			}
			i++
			continue
		}

		// A term starts with the name of a field and an operator.
		mut j := i
		for j < input.len && (input[j].is_letter() || input[j] == `_`) {
			j++
		}
		mut op := ''
		for candidate in ['!:', '!~', '>=', '<=', ':', '~', '>', '<', '!=', '='] {
			if j > i && input[j..].starts_with(candidate) {
				op = candidate
				break
			}
		}
		if op != '' {
			field := input[i..j].to_lower()
			// An exact match used to be "=".
			if op.ends_with('=') && op[0] !in [`>`, `<`] {
				exact := op.replace('=', ':')
				return error('use ${field}${exact} for an exact match, not ${field}${op}')
			}
			if field !in schema.fields {
				return error('unknown field "${field}", the fields are: ${schema.fields.keys().join(', ')}')
			}
			value, _, end := lex_filter_value(input, j + op.len)!
			tokens << Token{
				kind:  .term
				field: field
				op:    op
				value: value
			}
			i = end
			continue
		}

		value, quoted, end := lex_filter_value(input, i)!
		i = end
		keyword := value.to_lower()
		tokens << Token{
			kind:  if quoted {
				.word
			} else if keyword == 'and' {
				.key_and
			} else if keyword == 'or' {
				.key_or
			} else if keyword == 'not' {
				.key_not
			} else {
				.word
			}
			value: value
		}
	}

	return tokens
}

// lex_filter_value reads a value up to a space or a parenthesis that isn't in
// double quotes. It returns the value without the quotes, if it had any quotes,
// and where it ends.
fn lex_filter_value(input string, start int) !(string, bool, int) {
	mut value := []u8{}
	mut quoted := false
	mut i := start
	for i < input.len && !input[i].is_space() && input[i] != `(` && input[i] != `)` {
		if input[i] == `"` {
			quoted = true
			end := input.index_after('"', i + 1) or { return error('missing closing "') }
			value << input[i + 1..end].bytes()
			i = end + 1
			continue
		}
		value << input[i]
		i++
	}

	return value.bytestr(), quoted, i
}

struct FilterParser {
	tokens []Token
	schema FilterSchema
mut:
	pos int
}

fn (mut p FilterParser) parse_or() !Filter {
	mut children := [p.parse_and()!]
	for p.pos < p.tokens.len && p.tokens[p.pos].kind == .key_or {
		p.pos++
		children << p.parse_and()!
	}
	if children.len == 1 {
		return children[0]
	}

	return Filter{
		kind:     .or
		children: children
	}
}

fn (mut p FilterParser) parse_and() !Filter {
	mut children := [p.parse_not()!]
	for p.pos < p.tokens.len && p.tokens[p.pos].kind !in [.key_or, .rpar] {
		if p.tokens[p.pos].kind == .key_and {
			p.pos++
		}
		children << p.parse_not()!
	}
	if children.len == 1 {
		return children[0]
	}

	return Filter{
		kind:     .and
		children: children
	}
}

fn (mut p FilterParser) parse_not() !Filter {
	if p.pos >= p.tokens.len {
		return error('the filter is incomplete')
	}

	token := p.tokens[p.pos]
	p.pos++
	match token.kind {
		.key_not {
			return Filter{
				kind:     .not
				children: [p.parse_not()!]
			}
		}
		.lpar {
			filter := p.parse_or()!
			if p.pos >= p.tokens.len || p.tokens[p.pos].kind != .rpar {
				return error('missing ")"')
			}
			p.pos++
			return filter
		}
		.term {
			return new_term(token, p.schema.fields[token.field])
		}
		.word {
			return Filter{
				kind:       .word
				value:      token.value.to_lower()
				any_fields: p.schema.any_fields
			}
		}
		.rpar {
			return error('unexpected ")"')
		}
		.key_and, .key_or {
			return error('unexpected "${token.value}"')
		}
	}
}

// new_term checks the value of a term for the kind of its field.
fn new_term(token Token, kind FieldKind) !Filter {
	contains := token.op.ends_with('~')
	negate := token.op.starts_with('!')
	value := token.value.to_lower()

	if token.op[0] in [`>`, `<`] {
		return new_comparison(token, kind, value)
	}

	// Contains is always on the text, and so is a field without a value.
	if contains || value == '' || kind == .text {
		return Filter{
			kind:       .term
			field:      token.field
			field_kind: kind
			contains:   contains
			negate:     negate
			value:      value
		}
	}

	mut from := value
	mut to := value
	if value.contains('..') {
		from = value.all_before('..')
		to = value.all_after('..')
		if from == '' && to == '' {
			return error('${token.field}:.. needs a value on at least one side')
		}
	}

	mut filter := Filter{
		kind:       .term
		field:      token.field
		field_kind: kind
		negate:     negate
		value:      value
		is_range:   true
	}
	match kind {
		.date {
			lo, _ := if from == '' { '', '' } else { date_period(from)! }
			_, hi := if to == '' { '', '' } else { date_period(to)! }
			return Filter{
				...filter
				lo: lo
				hi: hi
			}
		}
		.number {
			return Filter{
				...filter
				lo_n: if from == '' { -1 } else { parse_number(from)! }
				hi_n: if to == '' { -1 } else { parse_number(to)! }
			}
		}
		.duration, .short_duration {
			return Filter{
				...filter
				lo_n: if from == '' { -1 } else { parse_duration_as(kind, from)! }
				hi_n: if to == '' { -1 } else { parse_duration_as(kind, to)! }
			}
		}
		.text {}
	}

	return filter
}

// new_comparison is a term with >, >=, < or <=, which is a range with one end.
// For a date that is a year or a month, > is after the end of that period and <
// is before the start of it.
fn new_comparison(token Token, kind FieldKind, value string) !Filter {
	if kind == .text {
		return error('${token.op} can not be used with ${token.field}, only with dates, numbers and durations')
	}
	if value == '' || value.contains('..') {
		return error('${token.field}${token.op} needs a single value')
	}

	is_lo := token.op[0] == `>`
	exclusive := token.op.len == 1
	mut filter := Filter{
		kind:         .term
		field:        token.field
		field_kind:   kind
		value:        value
		is_range:     true
		lo_exclusive: is_lo && exclusive
		hi_exclusive: !is_lo && exclusive
	}
	if kind == .date {
		first, last := date_period(value)!
		// The limit is the other end of the period when it's not included.
		limit := if is_lo == exclusive { last } else { first }
		return Filter{
			...filter
			lo: if is_lo { limit } else { '' }
			hi: if is_lo { '' } else { limit }
		}
	}

	n := if kind == .number { parse_number(value)! } else { parse_duration_as(kind, value)! }
	return Filter{
		...filter
		lo_n: if is_lo { n } else { -1 }
		hi_n: if is_lo { -1 } else { n }
	}
}

fn all_digits(s string) bool {
	return s.len > 0 && s.bytes().all(it.is_digit())
}

// date_period returns the first and last day of a date that is a year (2026),
// a month (2026-05) or a day (2026-05-17).
fn date_period(date string) !(string, string) {
	parts := date.split('-')
	valid := parts.len in [1, 2, 3] && parts[0].len == 4 && parts.all(all_digits(it))
		&& parts[1..].all(it.len == 2)
	if !valid {
		return error('"${date}" is not a date, use YYYY, YYYY-MM or YYYY-MM-DD')
	}

	return match parts.len {
		1 { '${date}-01-01', '${date}-12-31' }
		2 { '${date}-01', '${date}-31' }
		else { date, date }
	}
}

fn parse_number(s string) !int {
	if !all_digits(s) {
		return error('"${s}" is not a number')
	}

	return s.int()
}

fn parse_duration_as(kind FieldKind, s string) !int {
	return if kind == .short_duration { parse_short_duration(s)! } else { parse_duration(s)! }
}

// parse_short_duration returns the seconds of M:SS or H:MM:SS, or of a number
// of minutes.
fn parse_short_duration(s string) !int {
	if all_digits(s) {
		return s.int() * 60
	}
	parts := s.split(':')
	if parts.len !in [2, 3] || !parts.all(all_digits(it)) || parts[1..].any(it.len != 2) {
		return error('"${s}" is not a time, use M:SS, H:MM:SS or a number of minutes')
	}

	mut seconds := 0
	for part in parts {
		seconds = seconds * 60 + part.int()
	}
	return seconds
}

// parse_duration returns the seconds of H:MM or H:MM:SS, or of a number of
// minutes.
fn parse_duration(s string) !int {
	if all_digits(s) {
		return s.int() * 60
	}
	parts := s.split(':')
	if parts.len !in [2, 3] || !parts.all(all_digits(it)) || parts[1..].any(it.len != 2) {
		return error('"${s}" is not a duration, use H:MM, H:MM:SS or a number of minutes')
	}

	seconds := if parts.len == 3 { parts[2].int() } else { 0 }
	return parts[0].int() * 3600 + parts[1].int() * 60 + seconds
}

fn (f Filter) matches(m FilterRecord) bool {
	match f.kind {
		.all {
			return true
		}
		.and {
			return f.children.all(it.matches(m))
		}
		.or {
			return f.children.any(it.matches(m))
		}
		.not {
			return !f.children[0].matches(m)
		}
		.word {
			return f.any_fields.any(m.field(it).to_lower().contains(f.value))
		}
		.term {
			return f.matches_term(m) != f.negate
		}
	}
}

fn (f Filter) matches_term(m FilterRecord) bool {
	text := m.field(f.field).to_lower()
	if f.contains {
		return text.contains(f.value)
	}
	if !f.is_range {
		return text == f.value
	}

	// A mix that doesn't have the field isn't in any range.
	if text == '' {
		return false
	}
	match f.field_kind {
		.date {
			// The date of the mix can be a year or a month as well, and all of
			// that period has to be in the range.
			mut date := text
			if date.len > 10 {
				date = date[..10]
			}
			lo, hi := date_period(date) or { return false }
			return (f.lo == '' || lo > f.lo || (lo == f.lo && !f.lo_exclusive))
				&& (f.hi == '' || hi < f.hi || (hi == f.hi && !f.hi_exclusive))
		}
		.number {
			// int() stops at the "/" of a track like "3/12".
			return f.in_number_range(text.int())
		}
		.duration, .short_duration {
			// The text is the duration as it's shown.
			seconds := parse_duration_as(f.field_kind, text) or { return false }
			return f.in_number_range(seconds)
		}
		.text {
			return false
		}
	}
}

fn (f Filter) in_number_range(n int) bool {
	return (f.lo_n < 0 || n > f.lo_n || (n == f.lo_n && !f.lo_exclusive))
		&& (f.hi_n < 0 || n < f.hi_n || (n == f.hi_n && !f.hi_exclusive))
}
