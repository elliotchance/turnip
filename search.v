module main

import os

// search_limit is how many mixes a search finds at most.
const search_limit = 10

// MixMatch is a mix that a search found.
struct MixMatch {
	id     string
	artist string
	title  string
}

// search_mixes finds the mixes that have every word of a text somewhere in
// their artist or title, which can be in any order and only a part of a word
// (such as "tran 65"). Case and accents don't matter, so "tiesto" finds
// Tiësto. The newest are first. Nothing is found without a word.
//
// The words are looked for here rather than with LIKE, as vsql can't ignore
// accents, and reading the names of thousands of mixes takes about 0.1s.
fn search_mixes(db_path string, text string, limit int) ![]MixMatch {
	words := without_accents(text).fields()
	if words.len == 0 {
		return []
	}

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut found := []MixMatch{}
	for row in db.query('SELECT id, artist, title, name, path FROM mixes_data ORDER BY "DATE" DESC, title, path')! {
		artist := row.get_string('ARTIST')!
		mut title := row.get_string('TITLE')!
		if title == '' {
			title = row.get_string('NAME')!
		}
		if title == '' {
			title = os.file_name(row.get_string('PATH')!)
		}
		name := without_accents('${artist} ${title}')
		if words.all(name.contains(it)) {
			found << MixMatch{
				id:     row.get_string('ID')!
				artist: artist
				title:  title
			}
			if found.len == limit {
				break
			}
		}
	}

	return found
}

// plain_letters are the letters that each has accents (or is otherwise typed
// as something else), by what they are typed as.
const plain_letters = {
	'a':  'àáâãäåāăą'
	'ae': 'æ'
	'c':  'çćč'
	'd':  'ðďđ'
	'e':  'èéêëēėęě'
	'g':  'ğģ'
	'i':  'ìíîïīįı'
	'k':  'ķ'
	'l':  'ļľł'
	'n':  'ñńņň'
	'o':  'òóôõöøōő'
	'oe': 'œ'
	'r':  'ŕř'
	's':  'śşšș'
	'ss': 'ß'
	't':  'ţťț'
	'u':  'ùúûüūůűų'
	'y':  'ýÿ'
	'z':  'źżž'
}

const accents = accent_letters()

fn accent_letters() map[rune]string {
	mut letters := map[rune]string{}
	for plain, accented in plain_letters {
		for letter in accented.runes() {
			letters[letter] = plain
		}
	}

	return letters
}

// without_accents is a text in lower case without its accents, to compare it
// with what is typed.
fn without_accents(text string) string {
	if text.is_ascii() {
		return text.to_lower()
	}

	mut plain := ''
	for letter in text.runes() {
		plain += plain_letter(letter)
	}

	return plain
}

// plain_letter is what a letter is typed as, in lower case. It's nothing for an
// accent that is a character of its own after its letter.
fn plain_letter(letter rune) string {
	lower := letter.to_lower()
	if lower >= 0x300 && lower <= 0x36f {
		return ''
	}

	return accents[lower] or { lower.str() }
}

// highlight is a text as HTML with every part that is one of the words marked,
// where the words are without accents (see without_accents). It's marked as it
// is written, so "tiesto" marks Tiësto.
fn highlight(text string, words []string) string {
	letters := text.runes()
	mut plain := ''
	// Which letter each byte of the plain text is from.
	mut from := []int{}
	for i, letter in letters {
		part := plain_letter(letter)
		plain += part
		from << []int{len: part.len, init: i}
	}

	mut marked := []bool{len: letters.len}
	for word in words {
		if word == '' {
			continue
		}
		mut at := plain.index(word) or { continue }
		for {
			for i in from[at] .. from[at + word.len - 1] + 1 {
				marked[i] = true
			}
			at = plain.index_after(word, at + 1) or { break }
		}
	}
	// An accent of its own goes with its letter.
	for i in 1 .. letters.len {
		if marked[i - 1] && plain_letter(letters[i]) == '' {
			marked[i] = true
		}
	}

	mut html := ''
	mut start := 0
	for i in 1 .. letters.len + 1 {
		if i < letters.len && marked[i] == marked[start] {
			continue
		}
		if start < letters.len {
			part := esc(letters[start..i].string())
			html += if marked[start] { '<mark>${part}</mark>' } else { part }
		}
		start = i
	}

	return html
}

// print_matches prints what a search found.
fn print_matches(matches []MixMatch) {
	if matches.len == 0 {
		println('No mixes match')
		return
	}

	mut rows := [['MIX_ID', 'ARTIST', 'TITLE']]
	for match_ in matches {
		rows << [match_.id, shown_name(match_.artist), match_.title]
	}
	print_table(rows, [])
}

// matches_html is what a search found as the list under the search box, where
// each goes to the edit page of its mix, with the words of the text that was
// searched for marked. from is the view that the edit page goes back to.
fn matches_html(matches []MixMatch, text string, from string) string {
	if matches.len == 0 {
		return '<p>No mixes match</p>'
	}

	words := without_accents(text).fields()
	mut links := []string{}
	for match_ in matches {
		artist := if match_.artist == '' { unknown_html } else { highlight(match_.artist, words) }
		links << '<a href="${esc(edit_address(mixes_kind, match_.id, from))}"><span class="of-artist">${artist}</span> ${highlight(match_.title, words)}</a>'
	}

	return links.join('\n')
}

// search_html is the search box before the tabs. It isn't in a form, so Enter does
// nothing.
const search_html = '<div class="search">
<input type="search" id="search" placeholder="Search..." aria-label="Search the mixes" autocomplete="off" autocapitalize="off" spellcheck="false">
<div id="matches" hidden></div>
</div>'

// search_js lists the matches as the words are typed, and hides them when there
// is a click somewhere else. An answer to what was typed before is dropped.
const search_js = r'
(function () {
	var input = document.getElementById("search");
	var list = document.getElementById("matches");
	var timer = 0;
	var asked = 0;
	// The edit page goes back to the view that is open, or to the one that
	// the page that is open goes back to.
	function from() {
		if (location.pathname.indexOf("/views/") === 0) return location.pathname + location.search;
		return new URLSearchParams(location.search).get("from") || "";
	}
	function find() {
		var text = input.value.trim();
		var ask = ++asked;
		if (text === "") {
			list.hidden = true;
			return;
		}
		fetch("/search?" + new URLSearchParams({ q: text, from: from() })).then(function (response) {
			return response.text().then(function (body) {
				if (ask !== asked) return;
				if (response.ok) list.innerHTML = body;
				else list.textContent = body;
				list.classList.remove("old");
				list.hidden = false;
			});
		}).catch(function (error) {
			if (ask !== asked) return;
			list.textContent = error.message;
			list.classList.remove("old");
			list.hidden = false;
		});
	}
	input.addEventListener("input", function () {
		clearTimeout(timer);
		// What is listed is for what was typed before.
		asked++;
		list.classList.add("old");
		if (!list.querySelector("a")) list.hidden = true;
		timer = setTimeout(find, 120);
	});
	input.addEventListener("focus", function () {
		if (list.hidden && input.value.trim() !== "") find();
	});
	document.addEventListener("click", function (event) {
		if (!event.target.closest(".search")) {
			asked++;
			clearTimeout(timer);
			list.hidden = true;
		}
	});
})();
'
