module main

// TrackName is what the artist and title of a track in a cue sheet are split
// into. The title is as a title of a line of a tracklist (see
// tracklist_text.v): "Title (Version) [Label] {Comment}", where each of those is
// left out without one.
struct TrackName {
	// artist and title are empty for one that isn't known, which is written as
	// "ID" in a cue sheet.
	artist string
	title  string
	// version is from the parentheses at the end of the title, such as
	// "Frank Dueffel Remix" of "Taurus (Frank Dueffel Remix)". It's empty for a
	// track that has no version, which is not the same as a version that isn't
	// known (see unknown_version).
	version string
	// label and notes (the comment, such as "Tune of the Week") are about the
	// track in that mix, and not of the track.
	label string
	notes string
}

// track_name splits the artist and title of a track in a cue sheet.
fn track_name(artist string, title string) TrackName {
	chars := trim_chars(track_chars(title))
	mut label, mut comment, without := take_label_comment(chars, false) or { '', '', chars }
	mut version, rest, note := take_version(without)
	// A version can be in square brackets instead, such as
	// "Shush [Alex O'Rion Deep Dub Mix]", where it's not a label. Not a label
	// in capitals (as some write them, such as "[REPRISE]"), or a guest mix,
	// which is of the show (such as "Intro [Fatum Guest Mix]").
	if version == '' && label != '' && ends_with_version(label) && label != label.to_upper()
		&& !lower_words(label).join(' ').ends_with('guest mix') {
		version = label
		label = ''
	}
	if comment == '' {
		comment = note
	}

	return TrackName{
		artist:  known_name(artist)
		title:   known_name(chars_text(rest))
		version: version
		label:   label
		notes:   comment
	}
}

// take_version takes the version from the end of a title (without its label
// and comment), and returns it, what is before it, and a note that was after
// it. The version is in the parentheses at the end, except:
//
// - Parentheses of who is featured, such as "(feat. Lanie Gardner)", are of
// the title.
// - Versions in parentheses after each other are one, such as
// "Eximinds Remix (Intro Edit)" of "Vampire (Eximinds Remix) (Intro Edit)". It
// isn't for a mashup ("A (B Remix) vs. C (D Mix) (E Mashup)"), where only the
// last is of all of it.
// - What isn't a version after one is the note, such as "Tune of the Week" of
// "Title (A Remix) (Tune of the Week)".
// - Parentheses that aren't closed are a version, such as
// "Title (A Remix".
// - A version after the last " - " without parentheses, such as
// "Sunrise (Tritonia 358) - Deniz Koyu Remix".
fn take_version(chars []TrackChar) (string, []TrackChar, string) {
	version, rest := take_end_brackets(chars, `(`, `)`)
	if version == '' {
		return take_open_version(chars)
	}
	if is_featured(version) {
		return '', chars, ''
	}
	if is_mashup(chars_text(rest)) {
		return version, rest, ''
	}
	before, earlier := take_end_brackets(rest, `(`, `)`)
	if before == '' || is_featured(before) || !has_version_word(before) {
		return version, rest, ''
	}
	if has_version_word(version) {
		return '${before} (${version})', earlier, ''
	}

	return before, earlier, version
}

// take_open_version is the version of a title that doesn't end with
// parentheses (see take_version): one with parentheses that aren't closed, or
// after the last " - ". It's none if neither is a version.
fn take_open_version(chars []TrackChar) (string, []TrackChar, string) {
	mut depth := 0
	mut open := -1
	for i, c in chars {
		if c.escaped {
			continue
		}
		if c.c == `(` {
			if depth == 0 {
				open = i
			}
			depth++
		} else if c.c == `)` && depth > 0 {
			depth--
		}
	}
	if depth == 1 && open > 0 {
		version := chars_text(chars[open + 1..])
		if ends_with_version(version) {
			return version, trim_chars(chars[..open]), ''
		}
	}
	text := chars_text(chars)
	if i := text.last_index(' - ') {
		version := text[i + 3..].trim_space()
		if i > 0 && !version.contains('(') && ends_with_version(version) {
			return version, trim_chars(track_chars(text[..i])), ''
		}
	}

	return '', chars, ''
}

// version_words are what a version has in it, such as "Remix" and "Edit".
const version_words = ['remix', 'mix', 'edit', 'dub', 'rework', 'bootleg', 'mashup', 'mash', 'version',
	'vip', 'instrumental', 'remaster', 'remastered', 'reprise', 'interpretation', 'remake', 'rmx',
	'flip', 'acapella', 'refix', 'redux', 'rerub', 'reconstruction', 'refill', 'revision', 'remode',
	'rebuild', 'reboot', 'cut', 'extended', 'smashup', 'respray']

// lower_words are the words of text in lower case, without what is between them.
fn lower_words(text string) []string {
	mut list := []string{}
	mut word := []u8{}
	for c in text.to_lower().bytes() {
		if c.is_letter() || c.is_digit() || c >= 0x80 {
			word << c
		} else if word.len > 0 {
			list << word.bytestr()
			word = []u8{}
		}
	}
	if word.len > 0 {
		list << word.bytestr()
	}

	return list
}

// has_version_word is if text has a word of a version (see version_words).
fn has_version_word(text string) bool {
	return lower_words(text).any(it in version_words)
}

// ends_with_version is if the last word of text is one of a version, such as
// "Yotto Remix". It's stricter than has_version_word, for what isn't in
// parentheses.
fn ends_with_version(text string) bool {
	list := lower_words(text)

	return list.len > 0 && list.last() in version_words
}

// is_featured is if what is in parentheses is who is featured, such as
// "feat. Lanie Gardner".
fn is_featured(text string) bool {
	list := lower_words(text)

	return list.len > 0 && list[0] in ['feat', 'ft', 'featuring']
}

// is_mashup is if a title is of tracks together, such as "A vs. B".
fn is_mashup(text string) bool {
	return lower_words(text).any(it in ['vs', 'versus'])
}

// take_end_brackets is take_brackets, where brackets that aren't in pairs are
// only characters.
fn take_end_brackets(chars []TrackChar, open u8, close u8) (string, []TrackChar) {
	inside, rest := take_brackets(chars, open, close) or { return '', chars }

	return inside, rest
}

// known_name is empty for "ID", which is what an artist or a title that isn't
// known is written as.
fn known_name(name string) string {
	return if name.trim_space().to_lower() == 'id' { '' } else { name.trim_space() }
}

// unknown_version returns what follows the "ID" of a version that isn't known,
// such as " Remix" of "ID Remix" (a remix by an artist that isn't known). It's
// none for any other version. A version that isn't known is kept as it's
// written, because a track that has no version is not the same as it.
fn unknown_version(version string) ?string {
	lower := version.to_lower()
	if lower == 'id' || lower.starts_with('id ') {
		return version[2..]
	}

	return none
}

// shown_version is the version as it's printed, with the "ID" of one that isn't
// known in italics (if the terminal can show that).
fn shown_version(version string) string {
	rest := unknown_version(version) or { return version }

	return shown_name('') + rest
}

// unknown_name is what is shown for an artist or a title that isn't known.
const unknown_name = 'ID'
