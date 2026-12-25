module main

import math

// A tracklist is written as text, one track per line:
//
//   [H:MM:SS] #. Artist - Title (Version) [Label] {Comment}
//
// The time is where the track starts, which is left out for a track whose
// time isn't known (see estimate_starts). One that was estimated is written
// [~H:MM:SS], and is estimated again when it's written to a cue sheet, so a
// time is only known when it has no "~". When any are estimated, the others are
// written [ H:MM:SS] so that they line up (which is the same as without the
// space), so a "~" that is replaced by a space is a time that is known. The number is only to read it: the
// tracks are numbered from 1 in their order whatever it is, and it can be left
// out. " - "
// is between the artist and the title, so a "-" can be anywhere else, and a
// " - " in a name is written " \- ". The title can have parentheses, but the
// last ones at the end are the version. The version, the label and the comment
// are each left out without one, and are in that order. A "\" makes the
// character after it only that character (and "\\" is a "\"). An artist or a
// title that isn't known is "ID".

// TrackLine is a track of a tracklist as it's written.
struct TrackLine {
mut:
	// start is where it starts in seconds, or -1 if it isn't known.
	start f64 = -1
	// estimated is that start is an estimate, so it isn't known.
	estimated bool
	artist    string
	title     string
	version   string
	label     string
	comment   string
	// urls are the addresses of its track, which are in a cue sheet (see
	// cue_with_tracks) but not in the text of a tracklist.
	urls []string
}

// format_tracklist is the text of a tracklist.
fn format_tracklist(lines []TrackLine) string {
	mut text := []string{}
	width := lines.len.str().len
	padded := has_estimates(lines)
	for i, line in lines {
		text << format_track_line(i + 1, width, padded, line)
	}

	return text.join('\n')
}

// format_track_line is the line of a track, which is the number in the
// tracklist. The number has zeros in front of it to be width digits, so that
// the tracks line up. padded is that a time that is known has a space before
// it (see format_track_start).
fn format_track_line(number int, width int, padded bool, line TrackLine) string {
	mut text := format_track_start(line, padded)
	mut artist := escape_track_text(shown_track_name(line.artist))
	// So that it isn't a time or the number.
	if artist.starts_with('[') || (artist.len > 0 && artist[0].is_digit()) {
		artist = '\\' + artist
	}
	text += '${pad_number(number, width)}. ${artist} - ${format_track_title(line)}'

	return text
}

// format_track_start is the time of a track as it starts its line, with a
// space after it, which is "[~H:MM:SS] " for an estimate and nothing for a
// track whose time isn't known. A time that is known is "[ H:MM:SS] " when
// padded, to line up with the estimates.
fn format_track_start(line TrackLine, padded bool) string {
	if line.start < 0 {
		return ''
	}

	return if line.estimated {
		'[~${format_hms(line.start)}] '
	} else if padded {
		'[ ${format_hms(line.start)}] '
	} else {
		'[${format_hms(line.start)}] '
	}
}

// has_estimates is if any of the lines has a time that is estimated.
fn has_estimates(lines []TrackLine) bool {
	return lines.any(it.estimated && it.start >= 0)
}

// known_starts is where each track starts, which is -1 where it isn't known
// (an estimate isn't).
fn known_starts(lines []TrackLine) []f64 {
	return lines.map(if it.estimated { -1.0 } else { it.start })
}

// format_track_title is the title of a track as it's written in a tracklist
// and a cue sheet: "Title (Version) [Label] {Comment}". The labels are without
// their parents (see clean_labels).
fn format_track_title(line TrackLine) string {
	mut text := escape_track_text(shown_track_name(line.title))
	// So that what it ends with isn't the version, the label or the comment.
	if text.len > 0 && text[text.len - 1] in [`)`, `]`, `}`] {
		text = text[..text.len - 1] + '\\' + text[text.len - 1..]
	}
	for part, brackets in {
		line.version:             '()'
		clean_labels(line.label): '[]'
		line.comment:             '{}'
	} {
		if part.trim_space() != '' {
			text += ' ${brackets[0..1]}${escape_brackets(part.trim_space(), brackets)}${brackets[1..2]}'
		}
	}

	return text
}

// shown_track_name is an artist or a title as it's written, which is "ID" for
// one that isn't known.
fn shown_track_name(name string) string {
	return if name == '' { unknown_name } else { name }
}

// escape_track_text is an artist or a title with a "\" before each "\" and
// the "-" of a " - ".
fn escape_track_text(text string) string {
	return text.replace('\\', '\\\\').replace(' - ', ' \\- ')
}

// escape_brackets is a version, a label or a comment with a "\" before each
// "\", and before its brackets if they are not in pairs.
fn escape_brackets(text string, brackets string) string {
	escaped := text.replace('\\', '\\\\')
	mut depth := 0
	for c in text {
		if c == brackets[0] {
			depth++
		} else if c == brackets[1] {
			depth--
			if depth < 0 {
				break
			}
		}
	}
	if depth == 0 {
		return escaped
	}

	return escaped.replace(brackets[0..1], '\\' + brackets[0..1]).replace(brackets[1..2],
		'\\' + brackets[1..2])
}

// format_hms is seconds as H:MM:SS, which is how every duration and time of a
// track is written.
fn format_hms(seconds f64) string {
	s := int(math.floor(seconds))

	return '${s / 3600}:${s % 3600 / 60:02}:${s % 60:02}'
}

// parse_hms is the seconds of H:MM:SS or M:SS (where the first can be any
// number).
fn parse_hms(text string) !f64 {
	parts := text.split(':')
	if parts.len !in [2, 3] || !parts.all(it != '' && all_digits(it))
		|| parts[1..].any(it.len != 2 || it.int() > 59) {
		return error('"${text}" is not a time, it is H:MM:SS')
	}
	mut seconds := 0
	for part in parts {
		seconds = seconds * 60 + part.int()
	}

	return f64(seconds)
}

// TrackChar is a character of a line of a tracklist, which is escaped if it
// had a "\" before it.
struct TrackChar {
	c       u8
	escaped bool
}

fn track_chars(text string) []TrackChar {
	mut chars := []TrackChar{}
	mut i := 0
	for i < text.len {
		if text[i] == `\\` && i + 1 < text.len {
			chars << TrackChar{text[i + 1], true}
			i += 2
			continue
		}
		chars << TrackChar{text[i], false}
		i++
	}

	return chars
}

fn chars_text(chars []TrackChar) string {
	return chars.map(it.c).bytestr().trim_space()
}

fn is_char(chars []TrackChar, i int, c u8) bool {
	return i >= 0 && i < chars.len && chars[i].c == c && !chars[i].escaped
}

fn trim_chars(chars []TrackChar) []TrackChar {
	mut start := 0
	mut end := chars.len
	for start < end && is_char(chars, start, ` `) {
		start++
	}
	for end > start && is_char(chars, end - 1, ` `) {
		end--
	}

	return chars[start..end]
}

// parse_tracklist is the tracks of the text of a tracklist, where an empty line
// is nothing.
fn parse_tracklist(text string) ![]TrackLine {
	mut lines := []TrackLine{}
	for i, line in text.split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		lines << parse_track_line(line) or { return error('line ${i + 1}: ${err.msg()}') }
	}

	return lines
}

// parse_track_line is the track of a line of a tracklist.
fn parse_track_line(text string) !TrackLine {
	mut chars := trim_chars(track_chars(text.replace('\t', ' ')))
	mut line := TrackLine{}

	// The time, which is only digits and colons, and a "~" before it for an
	// estimate.
	if is_char(chars, 0, `[`) {
		for i in 1 .. chars.len {
			if is_char(chars, i, `]`) {
				mut inside := chars_text(chars[1..i]).trim_space()
				estimated := inside.starts_with('~')
				if estimated {
					inside = inside[1..].trim_space()
				}
				if inside != '' && inside.bytes().all(it.is_digit() || it == `:`) {
					line.start = parse_hms(inside)!
					line.estimated = estimated
					chars = trim_chars(chars[i + 1..])
				}
				break
			}
		}
	}

	// The number, which is only where it is.
	mut digits := 0
	for digits < chars.len && chars[digits].c.is_digit() && !chars[digits].escaped {
		digits++
	}
	if digits > 0 && is_char(chars, digits, `.`) {
		chars = trim_chars(chars[digits + 1..])
	}

	// The first " - ", as an artist can't have one. Then from the end of the
	// title: the comment and the label (in either order), and then the
	// version.
	for i in 0 .. chars.len - 2 {
		if is_char(chars, i, ` `) && is_char(chars, i + 1, `-`) && is_char(chars, i + 2, ` `) {
			artist := chars_text(chars[..i])
			mut title := trim_chars(chars[i + 3..])
			if artist == '' || title.len == 0 {
				break
			}
			line.label, line.comment, title = take_label_comment(title, true)!
			line.version, title = take_brackets(title, `(`, `)`)!
			line.artist = known_name(artist)
			line.title = known_name(chars_text(title))
			return line
		}
	}

	return error('there is no " - " between the artist and the title, such as: 1. Artist - Title')
}

// take_label_comment takes the label in square brackets and the comment in
// curly brackets from the end of a title, which can be in either order (they
// are always written with the label first). Brackets that aren't in pairs are
// an error if strict, and otherwise only characters.
fn take_label_comment(chars []TrackChar, strict bool) !(string, string, []TrackChar) {
	mut label := ''
	mut comment := ''
	mut rest := chars.clone()
	mut has_label := false
	mut has_comment := false
	for {
		end := rest.len - 1
		if !has_comment && is_char(rest, end, `}`) {
			comment, rest = take_brackets(rest, `{`, `}`) or {
				if strict {
					return err
				}
				break
			}
			has_comment = true
		} else if !has_label && is_char(rest, end, `]`) {
			label, rest = take_brackets(rest, `[`, `]`) or {
				if strict {
					return err
				}
				break
			}
			has_label = true
		} else {
			break
		}
	}

	return label, comment, rest
}

// take_brackets takes what is in brackets at the end of a line (which can have
// the same brackets in pairs in it), and returns it and what is before it. It's
// empty without them.
fn take_brackets(chars []TrackChar, open u8, close u8) !(string, []TrackChar) {
	end := chars.len - 1
	if !is_char(chars, end, close) {
		return '', chars
	}
	mut depth := 0
	for i := end; i >= 0; i-- {
		if is_char(chars, i, close) {
			depth++
		} else if is_char(chars, i, open) {
			depth--
			if depth == 0 {
				before := trim_chars(chars[..i])
				// Only brackets, such as "(Untitled)", is a title.
				if before.len == 0 {
					return '', chars
				}
				return chars_text(chars[i + 1..end]), before
			}
		}
	}

	return error('the "${close.ascii_str()}" at the end has no "${open.ascii_str()}", a "\\${close.ascii_str()}" is only the character')
}

// estimate_starts is where each track starts, where one that isn't known (-1)
// is estimated from the ones around it and how long the mix is, as MixNerd
// does. The second is which of them were estimated. A first track that starts
// at 0 is not an estimate.
fn estimate_starts(starts []f64, duration f64) ([]f64, []bool) {
	mut result := starts.clone()
	mut estimated := []bool{len: starts.len}
	known := []int{len: starts.len, init: index}.filter(starts[it] >= 0)
	if starts.len == 0 {
		return result, estimated
	}

	if known.len == 0 {
		step := duration / starts.len
		for i in 0 .. starts.len {
			result[i] = i * step
			estimated[i] = i > 0
		}
		return result, estimated
	}

	// Before the first that is known.
	if known[0] > 0 {
		mut step := math.max(starts[known[0]], 0) / known[0]
		if step <= 0 {
			step = 60
		}
		for i in 0 .. known[0] {
			result[i] = i * step
			estimated[i] = i > 0
		}
	}
	// Between the ones that are known.
	for k in 1 .. known.len {
		left, right := known[k - 1], known[k]
		gap := right - left - 1
		if gap <= 0 {
			continue
		}
		span := starts[right] - starts[left]
		step := if span > 0 { span / (gap + 1) } else { 60.0 }
		for offset in 1 .. gap + 1 {
			result[left + offset] = starts[left] + step * offset
			estimated[left + offset] = true
		}
	}
	// After the last that is known.
	last := known.last()
	remaining := starts.len - last - 1
	if remaining > 0 {
		span := math.max(duration - starts[last], 0)
		step := if span > 0 { span / (remaining + 1) } else { 60.0 }
		for offset in 1 .. remaining + 1 {
			result[last + offset] = starts[last] + step * offset
			estimated[last + offset] = true
		}
	}

	return result, estimated
}

// CueMix is what a cue sheet has of its mix (see cue_with_tracks), which is
// from the tags of its file (and its addresses).
struct CueMix {
	artist string
	title  string
	date   string
	genre  string
	urls   []string
}

// cue_with_tracks is a cue sheet of an audio file with the tracks of a
// tracklist. It starts with what wrote it and when (now), and then what it has
// of the mix: its REM GENRE, REM DATE, a REM URL for each address, PERFORMER
// and TITLE, in place of the ones it had (and none of what the mix doesn't
// have). The rest of what a cue sheet has before its tracks (such as its FILE)
// is kept. Every track has an INDEX, where one whose time isn't known is
// estimated (from the duration of the mix) and has "REM ESTIMATED" (which other
// programs leave). The title of a track is as it is in a tracklist, with its
// version, label and comment, and the label and the comment are also REM
// COMMENT and a REM LABEL for each label, so that they are kept if the title is
// changed without them. The addresses of each track are a REM URL each.
fn cue_with_tracks(existing string, audio_name string, mix CueMix, duration f64, lines []TrackLine, now string) !string {
	// What wrote it, which replaces what wrote it before. What it has of the
	// mix is from its tags, which replace what it had.
	mut header := [generated_by, 'REM Generated on ${now}']
	if mix.genre != '' {
		header << cue_rems('REM GENRE', mix.genre)
	}
	if mix.date != '' {
		header << cue_rems('REM DATE', mix.date)
	}
	for url in mix.urls {
		header << cue_rems('REM URL', url)
	}
	if mix.artist != '' {
		header << 'PERFORMER ${cue_quote(mix.artist)}'
	}
	if mix.title != '' {
		header << 'TITLE ${cue_quote(mix.title)}'
	}
	if existing.trim_space() != '' {
		files := parse_cue(existing)!
		if files.len > 1 {
			return error('the cue sheet is of ${files.len} files, so it can not be changed')
		}
		for line in existing.split_into_lines() {
			if line.trim_space().to_upper().starts_with('TRACK ') {
				break
			}
			upper := line.trim_space().to_upper()
			if upper.starts_with('REM GENERATED ') || upper.starts_with('REM URL ')
				|| upper.starts_with('REM DATE ') || upper.starts_with('REM GENRE ')
				|| upper.starts_with('PERFORMER ') || upper.starts_with('TITLE ') {
				continue
			}
			header << line.trim_right(' \t')
		}
		if files.len == 0 {
			header << 'FILE ${cue_quote(audio_name)} ${cue_file_type(audio_name)}'
		}
	} else {
		header << 'FILE ${cue_quote(audio_name)} ${cue_file_type(audio_name)}'
	}

	starts, estimated := estimate_starts(known_starts(lines), duration)
	mut text := header.clone()
	for i, line in lines {
		text << '  TRACK ${i + 1:02} AUDIO'
		text << '    TITLE ${cue_quote(format_track_title(line))}'
		// One REM LABEL for each label, which the title has together.
		for label in split_labels(clean_labels(line.label)) {
			text << cue_rems('    REM LABEL', label)
		}
		if line.comment.trim_space() != '' {
			text << cue_rems('    REM COMMENT', line.comment.trim_space())
		}
		for url in line.urls {
			text << cue_rems('    REM URL', url)
		}
		text << '    PERFORMER ${cue_quote(shown_track_name(line.artist))}'
		if estimated[i] {
			text << '    REM ESTIMATED'
		}
		text << '    INDEX 01 ${cue_index_time(starts[i])}'
	}

	return text.join('\n') + '\n'
}

// cue_quote is a value of a cue sheet in double quotes, which it can't have.
// A line of a cue sheet can't have several lines either, so they are one (see
// cue_rems for one that can be on several).
fn cue_quote(s string) string {
	return '"' + cue_value_lines(s).join(' ').replace('"', "'") + '"'
}

// cue_rems is a REM (such as "REM COMMENT") of a value for each line that it
// has, so that a value of several lines (such as a comment) reads as it is.
// Reading the lines back puts them together (see parse_cue).
fn cue_rems(rem string, value string) []string {
	return cue_value_lines(value).map('${rem} "${it.replace('"', "'")}"')
}

// cue_value_lines are the lines of a value (with any line ending), without
// those at the start and the end that are empty.
fn cue_value_lines(s string) []string {
	mut lines := s.replace('\r\n', '\n').replace('\r', '\n').split('\n').map(it.trim_right(' \t'))
	for lines.len > 0 && lines[0].trim_space() == '' {
		lines.delete(0)
	}
	for lines.len > 0 && lines.last().trim_space() == '' {
		lines.delete_last()
	}
	return lines
}

// cue_file_type is the type of an audio file in a cue sheet.
fn cue_file_type(name string) string {
	return match name.all_after_last('.').to_lower() {
		'mp3' { 'MP3' }
		'aif', 'aiff' { 'AIFF' }
		else { 'WAVE' }
	}
}

// cue_index_time is seconds as MM:SS:FF, where there are 75 frames in a
// second and the minutes are not limited to 59.
fn cue_index_time(seconds f64) string {
	whole := int(math.floor(seconds))
	frames := math.min(int(math.round((seconds - whole) * 75)), 74)

	return '${whole / 60:02}:${whole % 60:02}:${frames:02}'
}

// pad_number is number with zeros in front of it to be width digits.
fn pad_number(number int, width int) string {
	text := number.str()
	return if text.len < width { '0'.repeat(width - text.len) + text } else { text }
}
