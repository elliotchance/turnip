module main

import encoding.html
import net.urllib

// tracklists_site is where the tracklist of a mix is found. Its pages can't be
// read by turnip (it only answers a browser), so the browser sends the page of
// a tracklist to the app with a bookmarklet.
const tracklists_site = '1001tracklists.com'

// tracklists_search is the form of the site that searches for tracklists,
// which is posted with what to search for in tracklists_search_field.
const tracklists_search = 'https://www.1001tracklists.com/search/result.php'
const tracklists_search_field = 'main_search'

// tracklists_search_selection is what the form says to search, which is the
// tracklists.
const tracklists_search_selection = 'search_selection'
const tracklists_search_tracklists = '9'

// search_terms is what to search for to find the tracklist of a mix.
fn search_terms(mix Mix) string {
	return '${mix.artist} ${mix.title}'.trim_space()
}

// is_tracklists_url is if a URL is a page of the site.
fn is_tracklists_url(address string) bool {
	url := urllib.parse(address) or { return false }
	host := url.hostname().to_lower()

	return host == tracklists_site || host.ends_with('.${tracklists_site}')
}

// tracklist_title is the title of a tracklist from the HTML of its page, such
// as "Sound Quelle - Colorcast 291 2026-10-15". It's what the page says its
// title is for a link to it, or else the title of the page without the name of
// the site.
fn tracklist_title(page string) !string {
	mut title := meta_content(page, 'og:title') or { '' }
	if title == '' && page.contains('<title') {
		title = page.all_after('<title').all_after('>').all_before('</title>')
	}
	title = html.unescape(title, all: true).all_before(' | ').fields().join(' ')

	// Every page that isn't a tracklist has the name of the site first.
	if title == '' || title.to_lower().starts_with('1001tracklists') {
		return error('this page is not a tracklist')
	}

	return title
}

// meta_content is the content of the meta tag of a page that has a property.
fn meta_content(page string, property string) ?string {
	for part in page.split('<meta')[1..] {
		tag := part.all_before('>')
		if !tag.contains('property="${property}"') || !tag.contains('content="') {
			continue
		}

		return tag.all_after('content="').all_before('"')
	}

	return none
}

// find_mix is the mix that has an ID.
fn find_mix(db_path string, id string) !Mix {
	if id == '' || !all_hex(id) {
		return error('there is no mix ${id}')
	}
	mixes := find_mixes(db_path, parse_filter(['id:${id}'], mix_filter)!)!
	if mixes.len == 0 {
		return error('there is no mix ${id}')
	}

	return mixes[0]
}

fn all_hex(s string) bool {
	return s.bytes().all(it.is_hex_digit())
}
