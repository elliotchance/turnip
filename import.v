module main

import math
import net.urllib
import elliotchance.vsql.vsql

// tracklists_site is where the tracklist of a mix is found. Its pages can't be
// read by turnip (it only answers a browser), so the browser sends the page of
// a tracklist to the app with a bookmarklet.
const tracklists_site = '1001tracklists.com'

// tracklists_short_site is the short links of the site, such as
// https://1001.tl/1u7zqrvk, which go to the page of a tracklist.
const tracklists_short_site = '1001.tl'

// tracklists_search is the form of the site that searches for tracklists,
// which is posted with what to search for in tracklists_search_field.
const tracklists_search = 'https://www.1001tracklists.com/search/result.php'
const tracklists_search_field = 'main_search'

// tracklists_search_selection is what the form says to search, which is the
// tracklists.
const tracklists_search_selection = 'search_selection'
const tracklists_search_tracklists = '9'

// search_terms is what to search for to find the tracklist of a mix (see
// find_mix).
fn search_terms(mix map[string]string) string {
	return '${mix['file_artist']} ${mix['file_title']}'.trim_space()
}

// is_tracklists_url is if a URL is a page of the site.
fn is_tracklists_url(address string) bool {
	url := urllib.parse(address) or { return false }
	host := url.hostname().to_lower()

	return host == tracklists_site || host.ends_with('.${tracklists_site}')
}

// mix_tracklist_url is the first address of a mix that is the page of a
// tracklist on the site (or a short link to one), or none if it has none.
fn mix_tracklist_url(mix map[string]string) ?string {
	for address in (mix['urls'] or { '' }).split_into_lines() {
		url := address.trim_space()
		if is_tracklist_url(url) {
			return url
		}
	}

	return none
}

// is_tracklist_url is if a URL is the page of a tracklist on the site, or a
// short link to one.
fn is_tracklist_url(address string) bool {
	url := urllib.parse(address) or { return false }
	if url.hostname().to_lower() == tracklists_short_site {
		return url.path.trim('/') != ''
	}

	return is_tracklists_url(address) && url.path.starts_with('/tracklist/')
}

// tracklist_page_id is the ID of a tracklist on the site that its address has
// (the 2ffm6959 of https://www.1001tracklists.com/tracklist/2ffm6959/...), or
// none for an address that isn't of a tracklist.
fn tracklist_page_id(address string) ?string {
	if !is_tracklists_url(address) {
		return none
	}
	url := urllib.parse(address) or { return none }
	parts := url.path.trim('/').split('/')
	if parts.len < 2 || parts[0] != 'tracklist' || parts[1] == ''
		|| !parts[1].bytes().all(it.is_alnum()) {
		return none
	}

	return parts[1]
}

// mixes_with_tracklist are the IDs of the mixes that have the address of a
// tracklist on the site (by its ID, see tracklist_page_id), whatever the rest
// of the address is.
fn mixes_with_tracklist(db_path string, address string) ![]string {
	page_id := tracklist_page_id(address) or { return [] }
	result := run_query(db_path, "SELECT DISTINCT mix_id FROM mix_urls WHERE url LIKE '%/tracklist/${page_id}/%' OR url LIKE '%/tracklist/${page_id}'")!

	return result.rows.map(it[0].text)
}

// clean_tracklist_title is the title of a page of a tracklist without the name
// of the site, which is an error for a page that isn't a tracklist.
fn clean_tracklist_title(text string) !string {
	title := text.all_before(' | ').fields().join(' ')

	// Every page that isn't a tracklist has the name of the site first.
	if title == '' || title.to_lower().starts_with('1001tracklists') {
		return error('this page is not a tracklist')
	}

	return title
}

// find_mix is the mix that has an ID, as the text of each of its fields (by
// their names without mix_, see Kind.short). A
// field that it doesn't have is empty.
fn find_mix(db_path string, id string) !map[string]string {
	if id == '' || !all_hex(id) {
		return error('there is no mix ${id}')
	}
	result := run_query(db_path, 'SELECT * FROM mixes WHERE ${equals('mix_id', id)}')!
	if result.rows.len == 0 {
		return error('there is no mix ${id}')
	}

	mut mix := map[string]string{}
	for i, column in result.columns {
		mix[mixes_kind.short(column)] = result.rows[0][i].text
	}

	return mix
}

fn all_hex(s string) bool {
	return s.bytes().all(it.is_hex_digit())
}

// TracklistPage is what is read from the page of a tracklist (see
// parse_tracklist_page), the same as MixNerd does.
struct TracklistPage {
	url        string
	title      string
	duration   string
	artwork    string
	short_link string
	genre      string
	// source is the first source that the title links to, and sources are
	// all of them (see grouping_source).
	source  string
	sources []string
	tracks  []TracklistItem
}

// TracklistItem is a track of a tracklist on the site. time is when it starts
// as the site shows it (such as "1:02:03"), which it doesn't always have.
struct TracklistItem {
	artist string
	title  string
	time   string
	label  string
	// liked is that the heart of the track is on, which is only on a page
	// that was saved while signed in to the site (see liked_tracks).
	liked bool
mut:
	// with are the tracks played over it, from the "w/" rows after it (such
	// as an acappella), as "Artist - Title". They are in its comment.
	with []string
}

// TitleParts is the artist, title and date of the title of a tracklist, such
// as "Sound Quelle", "Colorcast 291" and "2026-10-15" of
// "Sound Quelle - Colorcast 291 2026-10-15" (or "Menno De Jong @ A State Of
// Trance Festival 300, Den Bosch 2007-05-17"). They are empty if it isn't like
// that. location is where a set at an event (with " @ ") was played, such as
// "Den Bosch" (see split_location).
struct TitleParts {
	artist   string
	title    string
	date     string
	location string
}

// split_location is the name and the location of the title of a set at an
// event (what is after " @ "). The location is what is after the first ", "
// that isn't in brackets, such as "Den Bosch" of "ASOT 300, Den Bosch". Or, if
// the title ends with brackets that have a ", " in them, it's what is in them
// without a date, such as "Tang Club, Beijing, China" of
// "A State Of Trance 320 (Tang Club, Beijing, China 2007-09-30)". The location
// is empty if there isn't one.
fn split_location(title string) (string, string) {
	text := title.trim_space()
	if text.ends_with(')') {
		mut depth := 0
		for i := text.len - 1; i >= 0; i-- {
			if text[i] == `)` {
				depth++
			} else if text[i] == `(` {
				depth--
				if depth == 0 {
					inside := text[i + 1..text.len - 1]
					name := text[..i].trim_space()
					if inside.contains(', ') && name != '' {
						return name, title_without_date(inside)
					}
					break
				}
			}
		}
	}

	mut depth := 0
	for i := 0; i + 1 < text.len; i++ {
		match text[i] {
			`(`, `[` { depth++ }
			`)`, `]` { depth-- }
			`,` {
				if depth <= 0 && text[i + 1] == ` ` {
					return text[..i].trim_space(), text[i + 2..].trim_space()
				}
			}
			else {}
		}
	}

	return text, ''
}

// is_stage is if the first part of what is after " @ " is a stage (or an area
// or a room) of an event, such as "Who's Afraid Of 138?! Stage" or "Area One",
// which is part of the location, rather than the name of the mix.
fn is_stage(text string) bool {
	words := text.to_lower().fields()
	if words.len < 2 {
		return false
	}
	last := words.last()

	return last.ends_with('stage') || last in ['area', 'room', 'tent', 'floor']
		|| words[0] in ['area', 'room', 'stage']
}

// parse_tracklist_title is the parts of the title of a tracklist. It's the
// same as the TitleParser of MixNerd: the date is the last one with a space
// before it, and the artist is before the last " - " or " @ " before that.
// Except, a set at an event can also be "<artist> - <name> @ <location>",
// where the location is all of what is after the " @ ", or
// "<artist> @ <stage>, <name>, <location>", where the stage is the start of
// the location (see is_stage).
fn parse_tracklist_title(raw string) TitleParts {
	// A longer dash is the same as a hyphen between the parts.
	text := raw.replace(' \u2013 ', ' - ').replace(' \u2014 ', ' - ')
	for i := text.len - 11; i >= 0; i-- {
		if text[i] != ` ` || !is_iso_date(text[i + 1..i + 11]) {
			continue
		}
		before := text[..i]
		for last := before.len - 3; last >= 0; last-- {
			if before[last..last + 3] in [' - ', ' @ '] && !in_brackets(before, last) {
				j := at_before_dash(before, last)
				title := before[j + 3..]
				if before[j + 1] == `@` && before[..j].contains(' - ') {
					// "<artist> - <name> @ <location>"
					k := before[..j].last_index(' - ') or { 0 }
					return TitleParts{
						artist:   before[..k]
						title:    before[k + 3..j].trim_space()
						date:     text[i + 1..i + 11]
						location: title.trim_space()
					}
				}
				if before[j + 1] == `@` {
					mut name, mut location := split_location(title)
					// "<artist> @ <stage>, <name>, <location>": the stage is
					// where it is.
					if is_stage(name) && location != '' {
						stage := name
						name = location.all_before(', ').trim_space()
						rest := if location.contains(', ') {
							location.all_after(', ').trim_space()
						} else {
							''
						}
						location = if rest == '' { stage } else { '${stage}, ${rest}' }
					}
					if location != '' {
						return TitleParts{
							artist:   before[..j]
							title:    name
							date:     text[i + 1..i + 11]
							location: location
						}
					}
				}
				return TitleParts{
					artist: before[..j]
					title:  title
					date:   text[i + 1..i + 11]
				}
			}
		}
	}

	// The date can also be after the artist, as in "<artist> - <date> <title>",
	// where the title is what is after it.
	for i := 0; i + 14 < text.len; i++ {
		if text[i..i + 3] in [' - ', ' @ '] && is_iso_date(text[i + 3..i + 13])
			&& text[i + 13] == ` ` {
			title := text[i + 14..].trim_space()
			if title != '' && i > 0 {
				return TitleParts{
					artist: text[..i]
					title:  title
					date:   text[i + 3..i + 13]
				}
			}
		}
	}

	// Without an artist, the title is what is before the date.
	for i := text.len - 11; i >= 0; i-- {
		if text[i] == ` ` && is_iso_date(text[i + 1..i + 11]) && text[i + 11..].trim_space() == '' {
			return TitleParts{
				title: text[..i].trim_space()
				date:  text[i + 1..i + 11]
			}
		}
	}

	return TitleParts{}
}

// at_before_dash is where the separator of the artist is when it is the " - " at
// pos: the first " @ " before it when nothing before that has a " - ", as in
// "Aly & Fila @ Future Sound Of Egypt 702 - UV Special (Casa Tulum Miami)",
// where the " - " is of the name. Otherwise it is pos.
fn at_before_dash(text string, pos int) int {
	if text[pos + 1] != `-` {
		return pos
	}
	for i := 0; i < pos; i++ {
		if text[i..i + 3] == ' @ ' && !in_brackets(text, i) {
			return if text[..i].contains(' - ') { pos } else { i }
		}
	}

	return pos
}

// in_brackets is if the position in text is inside brackets, such as the " - "
// of "Future Sound Of Egypt 941 (Year In Review - Part 1)", which isn't between
// the artist and the title.
fn in_brackets(text string, pos int) bool {
	mut depth := 0
	for c in text[..pos] {
		if c == `(` {
			depth++
		} else if c == `)` && depth > 0 {
			depth--
		}
	}

	return depth > 0
}

// parse_episode is the episode of a title, which is the number at the end of
// it, such as "291" of "Colorcast 291". It can be "#291", "Ep. 291" or
// "Episode 291". A number that looks like a year (such as "Ibiza 2026") isn't
// one, unless it's said to be an episode. What is before the first ", " is
// first, as what is after it is a subtitle, such as "259" of
// "Colorcast 259, Colorize" and "450" of "A State Of Trance 450, Day 1".
fn parse_episode(title string) string {
	if title.contains(', ') {
		episode := episode_at_end(title.all_before(', '))
		if episode != '' {
			return episode
		}
	}

	return episode_at_end(title)
}

// episode_at_end is the episode at the end of a title (see parse_episode).
fn episode_at_end(title string) string {
	// What is in brackets at the end is a subtitle, such as "941" of
	// "Future Sound Of Egypt 941 (Year In Review - Part 1)".
	if title.ends_with(')') {
		open := title.last_index('(') or { -1 }
		if open > 0 {
			return episode_at_end(title[..open].trim_space())
		}
	}
	words := title.fields()
	if words.len == 0 {
		return ''
	}
	mut word := words.last()
	mut said := words.len > 1 && words[words.len - 2].to_lower() in ['episode', 'ep', 'ep.', '#']
	if word.starts_with('#') {
		word = word[1..]
		said = true
	}
	for prefix in ['episode', 'ep.', 'ep'] {
		if word.len > prefix.len && word.to_lower().starts_with(prefix) {
			word = word[prefix.len..]
			said = true
			break
		}
	}
	if word == '' || !all_digits(word) {
		return ''
	}
	if !said && word.len == 4 && word[..2] in ['19', '20'] {
		return ''
	}

	return word
}

// title_without_date is a title without the date that a sync takes from it
// (see last_day), which is the one furthest right wherever it is, and what is
// between it and the rest (such as " - " or brackets around it). Such as
// "Colorcast 291" of "Colorcast 291 2026-10-15", "Symphony #10" of
// "2010-05-07 Symphony #10", or "Live - Amsterdam" of
// "Live - 2016-09-24 - Amsterdam". A title that is only a date is as it is.
fn title_without_date(title string) string {
	text := title.trim_space()
	i := last_day_index(text) or { return text }
	cut := ' \t-_:|.,'
	before := text[..i].trim_right('([').trim_right(cut)
	after := text[i + 10..].trim_left(')]')
	rest := if before == '' {
		after.trim_left(cut)
	} else if after.trim_left(cut) == '' {
		before
	} else {
		// What was between the date and what is after it (such as " - ")
		// stays, and is at least a space.
		between := after.trim_left(' \t')
		if between.len < after.len || !between[0].is_letter() {
			before + ' ' + between
		} else {
			before + ' ' + after
		}
	}.trim_space()

	return if rest == '' { text } else { rest }
}

// is_title_date is if text is a date as YYYY-MM-DD, where what is between the
// numbers can also be a "." or a "/".
fn is_title_date(text string) bool {
	return text.len == 10 && text[4] == text[7] && text[4] in [`-`, `.`, `/`]
		&& (text[..4] + text[5..7] + text[8..]).bytes().all(it.is_digit())
}

// is_iso_date is if text is a date as YYYY-MM-DD.
fn is_iso_date(text string) bool {
	return text.len == 10 && text[4] == `-` && text[7] == `-`
		&& text.bytes().filter(it != `-`).all(it.is_digit())
}

// tracklist_values are the variables of the page of a tracklist that a
// setting can have in it (see tracklist_variables).
fn tracklist_values(page TracklistPage) !map[string]string {
	full_title := clean_tracklist_title(page.title)!
	parts := parse_tracklist_title(full_title)
	short_link := page.short_link.trim_space()

	// Each starts with import_, as it's what is imported (see
	// tracklist_variables).
	name := if parts.title == '' { full_title } else { parts.title }
	return {
		'import_artist':      parts.artist
		'import_title':       name
		'import_full_title':  full_title
		'import_episode':     parse_episode(name)
		'import_location':    parts.location
		'import_date':        parts.date
		'import_year':        parts.date#[..4]
		'import_source':      grouping_source(page, name)
		// The genres are written together, as a mix has them.
		'import_genre':       join_genres(split_genres(page.genre))
		'import_track_count': if page.tracks.len == 0 { '' } else { page.tracks.len.str() }
		'import_tracklist':   tracks_text(page.tracks)
		'import_url':         page.url
		'import_short_url':   if short_link == '' || short_link.starts_with('http') {
			short_link
		} else {
			'https://${short_link}'
		}
		'import_cover':       page.artwork.trim_space()
		'import_duration':    page.duration.trim_space()
	}
}

// grouping_source is the source of a tracklist that is its grouping: the
// longest that the name of the mix has (such as "A State Of Trance" of
// "A State Of Trance 600 The Expedition", rather than the stage or the venue
// that the title also links to), or else the first.
fn grouping_source(page TracklistPage, name string) string {
	// The longest, so that "A State Of Trance Festival" is it rather than "A
	// State Of Trance" when the name has both.
	mut longest := ''
	for source in page.sources.map(it.trim_space()) {
		if source.len > longest.len && name.to_lower().contains(source.to_lower()) {
			longest = source
		}
	}
	if longest != '' {
		return longest
	}

	return page.source.trim_space()
}

// tracks_text is the tracks of a tracklist as the text of a tracklist (see
// tracklist_text.v). A track without a time (or with one that isn't a time) has
// none, and the title is split into the title and the version.
fn tracks_text(tracks []TracklistItem) string {
	mut lines := []TrackLine{}
	for track in tracks {
		name := track_name(track.artist.trim_space(), track.title.trim_space())
		mut comments := [name.notes].filter(it != '')
		// What is in square brackets in the title is the label of the track
		// when the page has none, and is kept in the comment when it isn't the
		// label that the page has (such as "Home [Black Hole]" of another).
		mut label := track.label.trim_space()
		if label == '' {
			label = name.label
		} else if name.label != '' && name.label.to_lower() != label.to_lower() {
			comments << name.label
		}
		comments << track.with.map('w/ ${it}')
		lines << TrackLine{
			start:   parse_hms(track.time.trim_space()) or { -1 }
			artist:  name.artist
			title:   name.title
			version: name.version
			label:   label
			comment: comments.join('; ')
		}
	}

	return format_tracklist(lines)
}

// mix_track_lines is the tracklist of a mix (by its ID) as it is now, and how
// long the mix is.
fn mix_track_lines(db_path string, id string) !([]TrackLine, f64) {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut path := ''
	mut duration := 0.0
	mut find := db.prepare('SELECT path, duration FROM mixes_data WHERE id = ?')!
	for row in find.query({
		'?1': vsql.new_varchar_value(id)
	})! {
		path = row.get_string('PATH')!
		duration = row.get_f64('DURATION')!
	}
	mut track_names := map[string][]string{}
	mut lines := []TrackLine{}
	mut find_lines := db.prepare('SELECT x.track_number, ${tracklist_columns.split(', ').map('x.' + it).join(', ')}, t.artist, t.title, t.version FROM tracklists_data x JOIN tracks_data t ON t.id = x.track_id WHERE x.mix_path = ? ORDER BY x.track_number')!
	for row in find_lines.query({
		'?1': vsql.new_varchar_value(path)
	})! {
		track_names[row.get_string('TRACK_ID')!] = [text_of(row.get('ARTIST')!),
			text_of(row.get('TITLE')!), text_of(row.get('VERSION')!)]
		lines << tracklist_line(row, track_names)!
	}

	return lines, duration
}

// fill_track_times is the tracks of an imported tracklist, each with a time.
// One that it doesn't have a time for has the time of the same track in now,
// which is the tracklist the mix has, if that time is known. The tracks of
// both are lined up in their order (see line_up_tracks), so a track that one
// of them doesn't have (such as an intro) is passed over, and the names only
// have to be like each other, as they are often written differently. Any that
// are still not known are estimated (from how long the mix is), as a cue sheet
// would have them.
fn fill_track_times(imported []TrackLine, now []TrackLine, duration f64) []TrackLine {
	mut lines := imported.clone()
	for i, j in line_up_tracks(lines, now, false) {
		if (lines[i].start < 0 || lines[i].estimated) && now[j].start >= 0 && !now[j].estimated {
			lines[i].start = now[j].start
			lines[i].estimated = false
		}
	}
	starts, estimated := estimate_starts(known_starts(lines), duration)
	for i, mut line in lines {
		if estimated[i] || line.start < 0 {
			line.start = starts[i]
			line.estimated = estimated[i]
		}
	}

	return lines
}

// lined_up_tracklist is the text of a tracklist (see format_tracklist) with
// empty lines (which are nothing) so that each track is on the same line as
// the track that it is in the tracklist now (see line_up_tracks), such as an
// empty line where an intro was. A track that the tracklist now doesn't have
// takes the place of one that it has that isn't in this one, or else is put
// after the line before it, as nothing can be put between the lines now.
fn lined_up_tracklist(lines []TrackLine, now []TrackLine) string {
	text := format_tracklist(lines).split('\n')
	if now.len == 0 || lines.len == 0 {
		return text.join('\n')
	}
	same := line_up_tracks(lines, now, false)
	mut shown := []string{}
	for i, line in text {
		mut at := shown.len
		if j := same[i] {
			if j > at {
				at = j
			}
		}
		for shown.len < at {
			shown << ''
		}
		shown << line
	}

	return shown.join('\n')
}

// min_track_likeness is how alike (see track_likeness) two tracks have to be
// to be the same track.
const min_track_likeness = 0.5

// max_track_time_apart is the most seconds that the starts of two tracks can
// be apart to be at the same place in a mix (see track_pairing), as times are
// often a little different in two tracklists of it.
const max_track_time_apart = 60.0

// line_up_tracks is which track of b (by its index) is the same as each track
// of a, or is at its place, for the ones that are. They are in the same order
// in both, and as many and as alike as they can be (see track_pairing): each
// of a or b can have tracks that the other doesn't. positional is that a track
// without a time can be at the place of any other one between the tracks that
// are lined up around them, as a line that is edited (by position) is.
fn line_up_tracks(a []TrackLine, b []TrackLine, positional bool) map[int]int {
	words_a := a.map(track_words(it))
	words_b := b.map(track_words(it))
	// best[i][j] is the most of the first i of a and the first j of b.
	mut best := [][]f64{len: a.len + 1, init: []f64{len: b.len + 1}}
	for i in 1 .. a.len + 1 {
		for j in 1 .. b.len + 1 {
			mut score := math.max(best[i - 1][j], best[i][j - 1])
			pairing := track_pairing(a[i - 1], b[j - 1], words_a[i - 1], words_b[j - 1],
				positional)
			if pairing > 0 {
				score = math.max(score, best[i - 1][j - 1] + pairing)
			}
			best[i][j] = score
		}
	}
	mut same := map[int]int{}
	mut i, mut j := a.len, b.len
	for i > 0 && j > 0 {
		pairing := track_pairing(a[i - 1], b[j - 1], words_a[i - 1], words_b[j - 1],
			positional)
		if pairing > 0 && best[i][j] == best[i - 1][j - 1] + pairing {
			same[i - 1] = j - 1
			i--
			j--
		} else if best[i][j] == best[i - 1][j] {
			i--
		} else {
			j--
		}
	}

	return same
}

// track_pairing is how much two tracks (with their words, see track_words) are
// the same, or at the same place in a mix, which is 0 for neither. Tracks that
// are alike (see track_likeness) are the most, then ones that start at about
// the same time (see max_track_time_apart) however they are named, as the
// tracks of a mix can be named differently (or were an ID). positional is
// that a track without a time can be at the place of any other, but only as
// little as there is.
fn track_pairing(a TrackLine, b TrackLine, words_a map[string]bool, words_b map[string]bool, positional bool) f64 {
	likeness := track_likeness(words_a, words_b)
	if likeness >= min_track_likeness {
		return 1 + likeness
	}
	if a.start >= 0 && b.start >= 0 {
		apart := math.abs(a.start - b.start)
		if apart <= max_track_time_apart {
			return 0.5 * (1 - apart / (2 * max_track_time_apart))
		}
		return 0
	}

	return if positional { 0.01 } else { 0 }
}

// track_words are the words of the artist and the title of a track, in lower
// case and without what is between them (such as "feat." or "&"), which is
// written in many ways. The version isn't, as it's often written differently.
fn track_words(line TrackLine) map[string]bool {
	mut words := map[string]bool{}
	text := '${line.artist} ${line.title}'.to_lower()
	mut word := []u8{}
	for c in '${text} '.bytes() {
		if c.is_letter() || c.is_digit() || c >= 0x80 {
			word << c
			continue
		}
		if word.len > 0 {
			w := word.bytestr()
			if w !in ['feat', 'ft', 'featuring', 'pres', 'presents', 'vs', 'and', 'with'] {
				words[w] = true
			}
			word = []u8{}
		}
	}

	return words
}

// track_likeness is how alike the words of two tracks are (see track_words),
// from 0 to 1: how many they both have of how many there are.
fn track_likeness(a map[string]bool, b map[string]bool) f64 {
	if a.len == 0 || b.len == 0 {
		return 0
	}
	mut both := 0
	for word, _ in a {
		if word in b {
			both++
		}
	}

	return f64(both) / f64(a.len + b.len - both)
}
