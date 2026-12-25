module main

import encoding.html as entities
import net.html
import elliotchance.vsql.vsql

// parse_tracklist_page is what the page of a tracklist (the whole of it as the
// browser has it, see tracklist_js) has, as the bookmarklet used to read it in
// the browser (the same as MixNerd does). Where the page is, is from its
// canonical link. As the page is kept (see mix_page_cache), it can be read
// again when there is more to read from it.
fn parse_tracklist_page(page string) TracklistPage {
	dom := html.parse(page)
	root := dom.get_root()
	mut tags := []&html.Tag{}
	all_tags(root, mut tags)

	mut url := ''
	for tag in tags {
		if tag.name == 'link' && (tag.attributes['rel'] or { '' }) == 'canonical' {
			url = unescape(tag.attributes['href'] or { '' })
			break
		}
	}
	if url == '' {
		for tag in tags {
			if tag.name == 'meta' && (tag.attributes['property'] or { '' }) == 'og:url' {
				url = unescape(tag.attributes['content'] or { '' })
				break
			}
		}
	}

	// The heading is the whole title, as the title of the page can leave out a
	// part (such as the name of the source when the artist has it too).
	heading := tags.filter(it.name == 'h1')
	mut title := if heading.len > 0 { tag_text(heading[0]) } else { '' }
	if title == '' {
		for tag in tags {
			if tag.name == 'title' {
				title = tag_text(tag)
				break
			}
		}
	}

	mut sources := []string{}
	if heading.len > 0 {
		for tag in descendants(heading[0]) {
			if tag.name == 'a' && (tag.attributes['href'] or { '' }).starts_with('/source/') {
				sources << tag_text(tag)
			}
		}
	}
	source := if sources.len > 0 { sources[0] } else { '' }

	// The length of the mix is of a player, such as "Player 1 [59:52]".
	players := tags.filter(it.name == 'li' && has_class(it, 'tBtn')).map(tag_text(it)).join('')
	duration := bracketed_duration(players)

	mut short_link := ''
	for tag in tags {
		if tag.name == 'div' && tag_text(tag) == 'Short link' {
			if next := next_element(tag) {
				short_link = tag_text(next)
				break
			}
		}
	}

	mut genre := ''
	for tag in tags {
		if (tag.attributes['id'] or { '' }) == 'tl_music_styles' {
			genre = tag_text(tag)
			break
		}
	}

	// A track starts at the last time that it has, or at the time that the
	// row after it corrects it to.
	items := tags.filter(it.name == 'div' && has_class(it, 'bItm'))
	mut starts := []string{}
	for item in items {
		line := raw_text(item)
		if line.contains('correct cue time is') {
			if starts.len > 0 {
				corrected := descendants(item).filter(has_class(it, 'italic'))
				starts[starts.len - 1] = if corrected.len > 0 { tag_text(corrected[0]) } else { '' }
			}
		} else if starts_with_number(line) {
			cues := descendants(item).filter(has_class(it, 'cue'))
			starts << if cues.len > 0 { tag_text(cues.last()) } else { '' }
		}
	}
	mut tracks := []TracklistItem{}
	for item in items {
		if !has_class(item, 'tlpItem') {
			continue
		}
		// A "w/" row is a track played over the one before it (such as an
		// acappella), which is in the comment of that one. The rows of the
		// parts of a mashup have no number, and aren't tracks.
		played_with := raw_text(item).trim_space().starts_with('w/')
		if !played_with && !starts_with_number(raw_text(item)) {
			continue
		}
		inside := descendants(item)
		names := inside.filter(it.name == 'meta' && (it.attributes['itemprop'] or { '' }) == 'name')
		name := if names.len > 0 {
			unescape(names[0].attributes['content'] or { '' }).trim_space()
		} else {
			values := inside.filter(it.name == 'span' && has_class(it, 'trackValue'))
			if values.len > 0 { tag_text(values[0]) } else { '' }
		}
		if played_with {
			if tracks.len > 0 && name != '' {
				tracks[tracks.len - 1].with << name
			}
			continue
		}
		// A track with several labels has each of them.
		labels := inside.filter(it.name == 'span' && (it.attributes['title'] or { '' }) == 'label').map(tag_text(it)).filter(it != '')
		at := name.index(' - ') or { -1 }
		tracks << TracklistItem{
			artist: if at < 0 { '' } else { name[..at].trim_space() }
			title:  if at < 0 { name.trim_space() } else { name[at + 3..].trim_space() }
			time:   if tracks.len < starts.len { starts[tracks.len] } else { '' }
			label:  labels.join(label_separator)
			liked:  inside.any(has_class(it, 'fa-heart') && has_class(it, 'active')
				&& (it.attributes['title'] or { '' }) == 'favorite track')
		}
	}

	return TracklistPage{
		url:        url
		title:      title
		duration:   duration
		artwork:    page_artwork(page, tags)
		short_link: short_link
		genre:      genre
		source:     source
		sources:    sources
		tracks:     tracks
	}
}

// keep_tracklist_page keeps the page of the tracklist of a mix (by its ID) as
// its mix_page_cache (compressed, as page_gzip), with when it was kept, in
// place of the one it had. It is
// an error for a page that isn't of a tracklist, as only those can be read (see
// tracklist_page_sets).
fn keep_tracklist_page(db_path string, id string, page string) ! {
	find_mix(db_path, id)!
	read := parse_tracklist_page(page)
	if !is_tracklists_url(read.url) {
		return error('this is not the page of a tracklist on ${tracklists_site}')
	}
	tracklist_values(read)!
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut keep := db.prepare('UPDATE mixes_data SET page_gzip = COMPRESS(TEXT_TO_BINARY(CAST(? AS VARCHAR))), page_cache_time = CURRENT_TIMESTAMP, ${modified} WHERE id = ?')!
	keep.query({
		'?1': vsql.new_varchar_value(page)
		'?2': vsql.new_varchar_value(id)
	})!
}

// kept_tracklist_page is the page of the tracklist that a mix (by its ID) has
// kept (see keep_tracklist_page).
fn kept_tracklist_page(db_path string, id string) !string {
	find_mix(db_path, id)!
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut kept := db.prepare('SELECT BINARY_TO_TEXT(DECOMPRESS(page_gzip)) AS page_cache FROM mixes_data WHERE id = ? AND page_gzip IS NOT NULL')!
	for row in kept.query({
		'?1': vsql.new_varchar_value(id)
	})! {
		page := row.get_string('PAGE_CACHE')!
		if page != '' {
			return page
		}
	}

	return error('the mix ${id} has no page of its tracklist, which is kept by: turnip import ${id} PAGE')
}

// tracklist_page_sets are the fields that the settings of 1001Tracklists set
// of a mix (see tracklist_sets) from the page of its tracklist that it has kept.
fn tracklist_page_sets(db_path string, id string) ![]SetArg {
	return page_sets(db_path, id, kept_tracklist_page(db_path, id)!)!
}

// page_sets are the fields that the settings of 1001Tracklists set of a mix (by
// its ID) from a page of its tracklist, which doesn't have to be kept yet (see
// tracklist_page_sets).
fn page_sets(db_path string, id string, page string) ![]SetArg {
	mut values := tracklist_values(parse_tracklist_page(page))!
	// Every track has a time: the one of the page, or else the one the mix
	// has for it, or else an estimate.
	now, duration := mix_track_lines(db_path, id)!
	values['import_tracklist'] = format_tracklist(fill_track_times(parse_tracklist(values['import_tracklist'])!,
		now, duration))
	settings := find_settings(db_path)!
	// A source that has an alias is the grouping of that name, and has that
	// name in the name of the mix too.
	for setting in settings {
		if setting.name == source_aliases_setting {
			source := values['import_source']
			values['import_source'] = aliased_source(parse_source_aliases(setting.value)!,
				source)
			values['import_title'] = aliased_name(values['import_title'], source, values['import_source'])
		}
	}

	fields := tracklist_fields(settings)
	add_mix_fields(db_path, id, fields, mut values)!

	return tracklist_sets(fields, values, db_path)!
}

// page_artwork is the cover art of the page of a tracklist: the last image of
// the artwork beside the tracklist in the style of the page (which is the
// largest, for the widest screen), or else the image of the page for sharing.
fn page_artwork(page string, tags []&html.Tag) string {
	mut artwork := ''
	mut at := 0
	for {
		i := page.index_after('#artworkLeft', at) or { break }
		at = i + 1
		end := page.index_after('}', i) or { break }
		rule := page[i..end]
		if start := rule.index('background-image:') {
			if url := css_url(rule[start..]) {
				artwork = url
			}
		}
	}
	if artwork != '' {
		return artwork
	}
	for tag in tags {
		if tag.name == 'meta' && (tag.attributes['property'] or { '' }) == 'og:image' {
			return unescape(tag.attributes['content'] or { '' })
		}
	}

	return ''
}

// css_url is the address of the first url() of CSS, without its quotes.
fn css_url(css string) ?string {
	i := css.index('url(') or { return none }
	end := css.index_after(')', i) or { return none }
	url := css[i + 4..end].trim_space().trim('"\'')

	return if url == '' { none } else { url }
}

// bracketed_duration is the first length in square brackets of text, such as
// "59:52" of "Player 1 [59:52]" (or "1:02:03"), as the site shows it.
fn bracketed_duration(text string) string {
	mut at := 0
	for {
		i := text.index_after('[', at) or { return '' }
		at = i + 1
		end := text.index_after(']', i) or { return '' }
		inside := text[i + 1..end]
		parts := inside.split(':')
		if parts.len in [2, 3] && parts.all(it.len > 0 && all_digits(it)) {
			return inside
		}
	}

	return ''
}

// starts_with_number is if text is a number and then more after a space, as a
// row of a track is (such as "01 Artist - Title").
fn starts_with_number(text string) bool {
	trimmed := text.trim_left(' \t\r\n')
	mut i := 0
	for i < trimmed.len && trimmed[i].is_digit() {
		i++
	}

	return i > 0 && i < trimmed.len && trimmed[i] in [` `, `\t`, `\r`, `\n`]
}

// all_tags are the tags of a page in the order that they are in it.
fn all_tags(tag &html.Tag, mut tags []&html.Tag) {
	mut stack := [tag]
	for stack.len > 0 {
		current := stack.pop()
		tags << current
		for i := current.children.len - 1; i >= 0; i-- {
			stack << current.children[i]
		}
	}
}

// descendants are the tags inside a tag, in the order that they are in it.
fn descendants(tag &html.Tag) []&html.Tag {
	mut tags := []&html.Tag{}
	all_tags(tag, mut tags)

	return tags[1..]
}

// next_element is the element after a tag in its parent.
fn next_element(tag &html.Tag) ?&html.Tag {
	if isnil(tag.parent) {
		return none
	}
	siblings := tag.parent.children
	for i, sibling in siblings {
		if sibling == tag {
			for next in siblings[i + 1..] {
				if next.name != '' && next.name != 'text' {
					return next
				}
			}
			break
		}
	}

	return none
}

// has_class is if a tag has a class.
fn has_class(tag &html.Tag, name string) bool {
	return (tag.attributes['class'] or { '' }).fields().contains(name)
}

// tag_text is the text of a tag as the browser has it, without the spaces at
// the start and the end.
fn tag_text(tag &html.Tag) string {
	return raw_text(tag).trim_space()
}

// raw_text is the text of a tag as the browser has it.
fn raw_text(tag &html.Tag) string {
	return unescape(tag.text())
}

// unescape is text of a page with every entity of it decoded (named, such as
// "&eacute;", and numbered), and a no-break space as a space, so that it is
// trimmed as one.
fn unescape(text string) string {
	return entities.unescape(text, all: true).replace('\u00a0', ' ')
}
