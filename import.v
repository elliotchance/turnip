module main

import net.urllib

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
	return '${mix['artist']} ${mix['title']}'.trim_space()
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

// TracklistPage is what the bookmarklet reads from the page of a tracklist
// (see tracklist_js), the same as MixNerd does.
struct TracklistPage {
	url        string
	title      string
	duration   string
	artwork    string
	short_link string
	genre      string
	source     string
	tracks     []TracklistItem
}

// TracklistItem is a track of a tracklist on the site. time is when it starts
// as the site shows it (such as "1:02:03"), which it doesn't always have.
struct TracklistItem {
	artist string
	title  string
	time   string
	label  string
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

// parse_tracklist_title is the parts of the title of a tracklist. It's the
// same as the TitleParser of MixNerd: the date is the last one with a space
// before it, and the artist is before the last " - " or " @ " before that.
// Except, a set at an event can also be "<artist> - <name> @ <location>",
// where the location is all of what is after the " @ ".
fn parse_tracklist_title(text string) TitleParts {
	for i := text.len - 11; i >= 0; i-- {
		if text[i] != ` ` || !is_iso_date(text[i + 1..i + 11]) {
			continue
		}
		before := text[..i]
		for j := before.len - 3; j >= 0; j-- {
			if before[j..j + 3] in [' - ', ' @ '] {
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
					name, location := split_location(title)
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
		'import_name':        name
		'import_episode':     parse_episode(name)
		'import_location':    parts.location
		'import_date':        parts.date
		'import_year':        parts.date#[..4]
		'import_grouping':    page.source.trim_space()
		'import_genre':       page.genre.trim_space()
		'import_track_count': if page.tracks.len == 0 { '' } else { page.tracks.len.str() }
		'import_tracklist':   tracks_text(page.tracks)
		'import_title':       full_title
		'import_url':         page.url
		'import_short_link':  if short_link == '' || short_link.starts_with('http') {
			short_link
		} else {
			'https://${short_link}'
		}
		'import_artwork':     page.artwork.trim_space()
		'import_duration':    page.duration.trim_space()
	}
}

// tracks_text is the tracks of a tracklist as the text of a tracklist (see
// tracklist_text.v). A track without a time (or with one that isn't a time) has
// none, and the title is split into the title and the version.
fn tracks_text(tracks []TracklistItem) string {
	mut lines := []TrackLine{}
	for track in tracks {
		name := track_name(track.artist.trim_space(), track.title.trim_space())
		lines << TrackLine{
			start:   parse_hms(track.time.trim_space()) or { -1 }
			artist:  name.artist
			title:   name.title
			version: name.version
			label:   track.label.trim_space()
			comment: name.notes
		}
	}

	return format_tracklist(lines)
}

// tracklist_js reads a page of a tracklist in the browser, the same as MixNerd
// does, as what is on the page is from its scripts. It's the result of
// tracklist_data.
const tracklist_js = r'
function tracklistData() {
	function text(element) { return element ? element.textContent.trim() : ""; }
	function all(selector, within) { return Array.prototype.slice.call((within || document).querySelectorAll(selector)); }
	var result = { url: location.href, title: document.title, duration: "", artwork: "", short_link: "", genre: "", source: "", tracks: [] };
	var duration = all("li.tBtn").map(function (e) { return e.textContent; }).join("").match(/\[((\d+:)?(\d+):(\d+))\]/);
	if (duration) result.duration = duration[1];
	var artwork = document.getElementById("artworkLeft");
	if (artwork) {
		var background = window.getComputedStyle(artwork).backgroundImage || artwork.style.backgroundImage || "";
		var url = background.match(/url\(["\x27]?(.*?)["\x27]?\)/);
		if (url) result.artwork = url[1];
	}
	all("div").some(function (e) {
		if (text(e) !== "Short link" || !e.nextElementSibling) return false;
		result.short_link = text(e.nextElementSibling);
		return true;
	});
	result.genre = text(document.getElementById("tl_music_styles"));
	result.source = text(document.querySelector("h1 a[href^=\"/source/\"]"));
	var starts = [];
	all("div.bItm").forEach(function (e) {
		var line = e.textContent;
		if (line.indexOf("correct cue time is") >= 0) {
			starts[starts.length - 1] = text(e.querySelector(".italic"));
		} else if (/^\s*\d+\s+/.test(line)) {
			var cues = all(".cue", e);
			starts.push(cues.length ? text(cues[cues.length - 1]) : "");
		}
	});
	all("div.bItm.tlpItem").forEach(function (e) {
		if (!/^\s*\d+\s+/.test(e.textContent)) return;
		var meta = e.querySelector("meta[itemprop=name]");
		var name = meta ? meta.getAttribute("content") : text(e.querySelector("span.trackValue"));
		var at = name.indexOf(" - ");
		result.tracks.push({
			artist: (at < 0 ? "" : name.slice(0, at)).trim(),
			title: (at < 0 ? name : name.slice(at + 3)).trim(),
			time: starts[result.tracks.length] || "",
			// A track with several labels has each of them.
			label: all("span[title=label]", e).map(text).filter(function (l) { return l; }).join(" / ")
		});
	});
	return result;
}
'
