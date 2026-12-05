module main

import encoding.html
import net
import net.urllib
import sync as stdsync
import time

// App is the web app. Each request opens the database, so the pages show what
// has been synced since the app was started.
struct App {
	db_path string
mut:
	// database is held while a request uses the database, because a vsql file
	// must not be opened by several threads of a process at once.
	database &stdsync.Mutex = stdsync.new_mutex()
	// pending_mix is the ID of the mix that a tracklist was last searched for,
	// which is the mix that the next page from the bookmarklet is for.
	pending_mix string
	// address is the host and port that the app was started with.
	address string
}

// Response is what a page of the app returns.
struct Response {
	status       string = '200 OK'
	content_type string = 'text/html; charset=utf-8'
	// location is where a redirect goes to.
	location string
	// forever is for what never changes at its address, so a browser doesn't
	// have to ask for it again.
	forever bool
	body    string
}

// run_app serves the web app until it's stopped.
//
// It has its own small HTTP server (only what a browser needs to GET a page
// and to post a form)
// rather than net.http.Server, because V generates C that doesn't compile when
// that is used in the same program as vsql: a field called "now" in vsql (that
// is a function with two results) is mixed up with time.now() in net.http.
fn run_app(db_path string, host string, port int) ! {
	// Fail now, rather than on the first request.
	mut db := open_db(db_path)!
	db.close()

	mut app := &App{
		db_path: db_path
		address: '${host}:${port}'
	}
	mut listener := net.listen_tcp(.ip, '${host}:${port}') or {
		return error('can not listen on ${host}:${port}, is turnip (or something else) already running there? Use --port for another port (${err.msg()})')
	}
	println('turnip is running at http://${host}:${port}')
	for {
		mut conn := listener.accept() or { continue }
		// Each connection has its own thread, so that one that is slow to send
		// its request (a browser opens connections before it needs them, and
		// they can stay silent) doesn't hold up the others.
		spawn app.serve(mut conn)
	}
}

// max_request is the most that is read of a request, which is far more than the
// page of a tracklist that the bookmarklet sends.
const max_request = 16 * 1024 * 1024

// serve answers the one request of a connection.
fn (mut app App) serve(mut conn net.TcpConn) {
	defer {
		conn.close() or {}
	}
	conn.set_read_timeout(10 * time.second)

	// Read all of the head, so that the browser isn't still sending when the
	// connection is closed.
	mut request := []u8{}
	mut buf := []u8{len: 4096}
	for request.len < max_request && !request.bytestr().contains('\r\n\r\n') {
		n := conn.read(mut buf) or { return }
		if n <= 0 {
			return
		}
		request << buf[..n]
	}

	// A form that is posted is in the body, which is as long as the head says.
	head := request.bytestr().all_before('\r\n\r\n')
	mut body_len := 0
	// The address that the browser has for the app, which the bookmarklet sends
	// the page to.
	mut host := app.address
	for line in head.split('\r\n') {
		if line.to_lower().starts_with('content-length:') {
			body_len = line.all_after(':').trim_space().int()
		}
		if line.to_lower().starts_with('host:') && is_host(line.all_after(':').trim_space()) {
			host = line.all_after(':').trim_space()
		}
	}
	body_start := head.len + 4
	for request.len < body_start + body_len && request.len < max_request {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		request << buf[..n]
	}
	body := if request.len > body_start { request[body_start..].bytestr() } else { '' }

	// The request line is "GET /path?query HTTP/1.1".
	parts := head.all_before('\r\n').split(' ')
	response := if parts.len != 3 {
		plain_response('400 Bad Request', 'bad request')
	} else {
		app.database.lock()
		answer := app.handle(parts[0], parts[1], body, host)
		app.database.unlock()
		answer
	}

	conn.write_string('HTTP/1.1 ${response.status}\r\n' +
		'Content-Type: ${response.content_type}\r\n' +
		if response.location == '' { '' } else { 'Location: ${response.location}\r\n' } +
		if response.forever { 'Cache-Control: public, max-age=31536000, immutable\r\n' } else { '' } +
		'Content-Length: ${response.body.len}\r\n' + 'Connection: close\r\n\r\n' +
		if parts[0] == 'HEAD' { '' } else { response.body }) or {}
}

// is_host is if a Host of a request is only a name or an IP address with a
// port, so that it can be written in the bookmarklet as it is.
fn is_host(host string) bool {
	return host != '' && host.bytes().all(it.is_alnum() || it in [`.`, `:`, `-`, `[`, `]`])
}

// plain_response is a response that is only a few words, for what a browser
// doesn't get to by following the links of the app.
fn plain_response(status string, body string) Response {
	return Response{
		status:       status
		content_type: 'text/plain; charset=utf-8'
		body:         body
	}
}

// redirect is the response that sends the browser to another page. After a
// form is posted, it makes the browser GET that page.
fn redirect(location string) Response {
	return Response{
		status:   '303 See Other'
		location: location
	}
}

// handle answers a request:
//
//   GET  /                   goes to the main view
//   GET  /views/<id>         a view, with its filter or the one in "q"
//   POST /views              adds a view of a type
//   POST /views/<id>/save    changes the filter of a view
//   POST /views/<id>/rename  changes the name of a view
//   POST /views/<id>/main    makes a view the main one
//   POST /views/<id>/remove  removes a view
//   GET  /mixes/<id>/find    searches for the tracklist of a mix on the site
//   GET  /mixes/<id>/edit    the form that changes a mix
//   POST /mixes/<id>/edit    changes a mix, by running the command for it
//   POST /import             the page of a tracklist, from the bookmarklet
//   GET  /covers/<id>        the image of a cover
fn (mut app App) handle(method string, target string, body string, host string) Response {
	if method !in ['GET', 'HEAD', 'POST'] {
		return plain_response('405 Method Not Allowed', 'method not allowed')
	}

	url := urllib.parse(target) or { urllib.URL{} }
	if url.path.starts_with('/covers/') {
		content_type, image := find_cover(app.db_path, url.path.all_after('/covers/')) or {
			return plain_response('404 Not Found', 'not found')
		}

		// The ID of a cover is from its image, so it never changes.
		return Response{
			content_type: content_type
			forever:      true
			body:         image.bytestr()
		}
	}

	views := find_views(app.db_path) or {
		return plain_response('500 Internal Server Error', err.msg())
	}
	tabs := Tabs{
		views:   views
		counts:  app.view_counts(views)
		address: host
	}
	if method == 'POST' {
		return app.post(tabs, url.path, body)
	}
	if url.path.starts_with('/mixes/') && url.path.ends_with('/edit') {
		return app.edit_page(tabs, url.path.all_after('/mixes/').all_before('/edit'),
			url.query().get('from') or { '' }, map[string]string{}, '')
	}
	if url.path.starts_with('/mixes/') && url.path.ends_with('/find') {
		return app.find_tracklist(tabs, url.path.all_after('/mixes/').all_before('/find'))
	}
	if url.path == '/' {
		// There is always a view, unless the table was changed by hand.
		view := main_view(views) or {
			return Response{
				body: tabs.shell('No tabs', '', '', '')
			}
		}

		return redirect(view.path())
	}
	for view in views {
		if url.path == view.path() {
			// Without a filter in the address it's the filter of the view, and
			// an empty one there is everything.
			return Response{
				body: app.view_page(tabs, view, url.query().get('q') or { view.query })
			}
		}
	}

	return plain_response('404 Not Found', 'not found')
}

// post answers the forms of the app, which change the views.
fn (mut app App) post(tabs Tabs, path string, body string) Response {
	form := urllib.parse_query(body) or { urllib.Values{} }
	if path.starts_with('/mixes/') && path.ends_with('/edit') {
		return app.save_edit(tabs, path.all_after('/mixes/').all_before('/edit'), form)
	}
	if path == '/import' {
		return app.import_page(tabs, form.get('url') or { '' }, form.get('html') or { '' })
	}
	if path == '/views' {
		view := add_view(app.db_path, form.get('type') or { '' }, '', '') or {
			return plain_response('400 Bad Request', err.msg())
		}

		return redirect(view.path())
	}

	// The others are /views/<id>/<action>.
	parts := path.split('/')
	if parts.len != 4 || parts[1] != 'views' {
		return plain_response('404 Not Found', 'not found')
	}
	id := parts[2]
	match parts[3] {
		'save' {
			query := form.get('q') or { '' }
			save_view_query(app.db_path, id, query) or {
				// The view with the filter as it was entered shows what is
				// wrong with it.
				for view in tabs.views {
					if view.id == id {
						return Response{
							status: '400 Bad Request'
							body:   app.view_page(tabs, view, query)
						}
					}
				}

				return plain_response('400 Bad Request', err.msg())
			}
		}
		'rename' {
			rename_view(app.db_path, id, form.get('name') or { '' }) or {
				return plain_response('400 Bad Request', err.msg())
			}
		}
		'main' {
			set_main_view(app.db_path, id) or { return plain_response('400 Bad Request', err.msg()) }
		}
		'remove' {
			remove_view(app.db_path, id) or { return plain_response('400 Bad Request', err.msg()) }

			return redirect('/')
		}
		else {
			return plain_response('404 Not Found', 'not found')
		}
	}

	return redirect('/views/${id}')
}

// find_tracklist searches the site for the tracklist of a mix, in the tab that
// the link of the mix opened. The mix is the one that the page of a tracklist
// from the bookmarklet is for, until another mix is searched for.
//
// The search of the site is a form that is posted, so this is a page that
// posts it.
fn (mut app App) find_tracklist(tabs Tabs, id string) Response {
	mix := find_mix(app.db_path, id) or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('No mix', err.msg())
		}
	}
	app.pending_mix = mix.id
	terms := search_terms(mix)

	return Response{
		body: tabs.shell('Find a tracklist', '', '', '<form class="search" id="search" method="post" action="${tracklists_search}" accept-charset="utf-8">
<input type="hidden" name="${tracklists_search_field}" value="${esc(terms)}">
<input type="hidden" name="${tracklists_search_selection}" value="${tracklists_search_tracklists}">
<p class="status">Searching 1001Tracklists for <b>${esc(terms)}</b>. Open the tracklist of the mix there, and then use the "Send to turnip" bookmark.</p>
<button type="submit">Search</button>
</form>
<script>document.getElementById("search").submit();</script>')
	}
}

// import_page takes the page of a tracklist that the bookmarklet sent, and
// sets the title of the mix that was searched for to the title of the
// tracklist. Then it shows that mix.
fn (mut app App) import_page(tabs Tabs, address string, page string) Response {
	if app.pending_mix == '' {
		return Response{
			status: '400 Bad Request'
			body:   tabs.message('No mix', 'There is no mix to send this to. Use "Find" on a mix first, and then send its tracklist.')
		}
	}
	if !is_tracklists_url(address) {
		return Response{
			status: '400 Bad Request'
			body:   tabs.message('Not a tracklist', 'This is not a page of 1001Tracklists. Use the bookmark on the tracklist of the mix there.')
		}
	}
	title := tracklist_title(page) or {
		return Response{
			status: '400 Bad Request'
			body:   tabs.message('Not a tracklist', 'There is no title of a tracklist in the page (${err.msg()}). Use the bookmark on the tracklist of the mix.')
		}
	}
	mix := find_mix(app.db_path, app.pending_mix) or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('No mix', err.msg())
		}
	}
	// The same command as from a shell, which writes the title to the audio
	// file and then syncs it.
	run_turnip(mix_command(app.db_path, mix.id, [SetArg{'title', title}])) or {
		return Response{
			status: '500 Internal Server Error'
			body:   tabs.message('Title not changed', err.msg())
		}
	}
	app.pending_mix = ''

	// The mix on its own, in the view of the mixes.
	mixes := tabs.page('mixes')
	if mixes.path == '' {
		return Response{
			body: tabs.message('Title changed', 'The title of the mix is now "${title}".')
		}
	}

	return redirect('${mixes.path}?q=${urllib.query_escape('id:${mix.id}')}')
}

// edit_page is the form that changes a mix. Each field that can be set has a
// checkbox, and only the ones that are checked are set. The command that does
// it is at the top, and the script of the page keeps it as the form is.
//
// from is the page to go back to after it's saved. enabled is the fields that
// are checked with their values, which is what was sent when there was a
// problem with it.
fn (app App) edit_page(tabs Tabs, id string, from string, enabled map[string]string, problem string) Response {
	mix := find_mix(app.db_path, id) or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('No mix', err.msg())
		}
	}

	// The fields that change the audio file are apart from the ones that
	// don't.
	mut file_fields := []string{}
	mut db_fields := []string{}
	for field in mix_edit_fields {
		checked := field.name in enabled
		value := if checked { enabled[field.name] } else { edit_value(mix, field.name) }
		off := if checked { '' } else { ' disabled' }
		// What the mix has now, which stays as it is while the field is edited.
		current := edit_value(mix, field.name)
		now := if current == '' { '<i>empty</i>' } else { esc(current) }
		input := if field.boolean {
			'<select name="${field.name}"${off}>
<option value="true"${if value == 'true' { ' selected' } else { '' }}>true</option>
<option value="false"${if value == 'true' { '' } else { ' selected' }}>false</option>
</select>'
		} else {
			'<input type="text" name="${field.name}" value="${esc(value)}" autocomplete="off"${off}>'
		}
		row := '<div class="field">
<label><input type="checkbox" name="set-${field.name}" data-field="${field.name}"${if checked {
			' checked'
		} else {
			''
		}}> ${field.label}</label>
<span class="now" title="The value now">${now}</span>
${input}
</div>'
		if field.name in id3_fields {
			file_fields << row
		} else {
			db_fields << row
		}
	}
	// What can't be changed, for reference.
	details := mix_details(app.db_path, mix) or { []MixDetail{} }
	about := details.map('<tr><th>${esc(it.label)}</th><td>${esc(it.value)}</td></tr>').join('\n')
	status := if problem == '' { '' } else { '<pre class="problem">${esc(problem)}</pre>' }
	base := shown_command(mix_command(app.db_path, mix.id, []))
	name := '${shown_html_name(mix.artist)} – ${esc(mix.title)}'

	return Response{
		status: if problem == '' { '200 OK' } else { '400 Bad Request' }
		body:   tabs.shell('Edit a mix', '', '', '<div class="edit">
<h2>${name}</h2>
<p class="status">Saving runs this command:</p>
<pre class="command" id="command" data-base="${esc(base)}">${esc(base)}</pre>
${status}
<form id="edit" method="post" action="/mixes/${mix.id}/edit">
<input type="hidden" name="from" value="${esc(from)}">
<fieldset>
<legend>Audio file</legend>
<p class="status">These are tags of the file, so setting them changes the file.</p>
<div class="field head"><span class="label">Set</span><span class="now">Now</span><span class="to">Change to</span></div>
${file_fields.join('\n')}
</fieldset>
<fieldset>
<legend>Database only</legend>
<p class="status">These only exist in the turnip database, so setting them does not change the file.</p>
<div class="field head"><span class="label">Set</span><span class="now">Now</span><span class="to">Change to</span></div>
${db_fields.join('\n')}
</fieldset>
<fieldset>
<legend>About the file</legend>
<p class="status">These can not be changed here.</p>
<table class="about">
${about}
</table>
</fieldset>
<div class="buttons">
<button type="submit" id="save">Save</button>
<button class="plain" type="button" onclick="history.back()">Cancel</button>
</div>
</form>
</div>
<script>${edit_js}</script>')
	}
}

// shown_html_name is the name of an artist, or "ID" in italics without one.
fn shown_html_name(name string) string {
	return if name == '' { '<i>${unknown_name}</i>' } else { esc(name) }
}

// edit_js keeps the edit page as its checkboxes are: a field can only be
// changed when it's checked, the command has the fields that are checked, and
// there is nothing to save without any. It quotes a value the same as
// shell_quote.
const edit_js = r'
(function () {
	var form = document.getElementById("edit");
	var command = document.getElementById("command");
	var quote = String.fromCharCode(39);
	function shellQuote(value) {
		if (/^[A-Za-z0-9_@%+=:,.\/-]+$/.test(value)) return value;
		return quote + value.split(quote).join(quote + "\\" + quote + quote) + quote;
	}
	function update() {
		var text = command.dataset.base;
		var any = false;
		form.querySelectorAll("[data-field]").forEach(function (box) {
			var input = form.elements[box.dataset.field];
			input.disabled = !box.checked;
			if (box.checked) {
				any = true;
				text += " -set-" + box.dataset.field + "=" + shellQuote(input.value);
			}
		});
		command.textContent = text;
		document.getElementById("save").disabled = !any;
	}
	form.addEventListener("input", update);
	form.addEventListener("change", update);
	// The browser keeps what was in the form when the page is gone back to.
	window.addEventListener("pageshow", update);
	update();
})();
'

// save_edit changes a mix to what the edit page sent, by running the command
// that the page showed. Then it goes back to where the mix was edited from.
fn (app App) save_edit(tabs Tabs, id string, form urllib.Values) Response {
	mix := find_mix(app.db_path, id) or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('No mix', err.msg())
		}
	}
	from := form.get('from') or { '' }
	mut enabled := map[string]string{}
	mut sets := []SetArg{}
	for field in mix_edit_fields {
		if _ := form.get('set-${field.name}') {
			value := form.get(field.name) or { '' }
			enabled[field.name] = value
			sets << SetArg{field.name, value}
		}
	}
	if sets.len > 0 {
		run_turnip(mix_command(app.db_path, mix.id, sets)) or {
			return app.edit_page(tabs, id, from, enabled, err.msg())
		}
	}

	// Only back to a view, as the address is from the form.
	if from.starts_with('/views/') {
		return redirect(from)
	}
	mixes := tabs.page('mixes')
	if mixes.path == '' {
		return redirect('/')
	}

	return redirect('${mixes.path}?q=${urllib.query_escape('id:${mix.id}')}')
}

fn esc(s string) string {
	return html.escape(s)
}

// Page is how a kind of thing is shown in the app, for the views of that kind.
// They all have the same layout: a filter at the top and a table of what
// matches it.
struct Page {
	// path is where the page is, which is the view that it's shown for.
	path string
	// noun is what the rows are, such as "mixes". It's the name of the page as
	// well.
	noun   string
	schema FilterSchema
	// example is a filter that is shown when there isn't one.
	example string
	columns []Column
}

struct Column {
	title string
	// number is for a column that is aligned to the right.
	number bool
}

const mixes_page = Page{
	noun:    'mixes'
	schema:  mix_filter
	example: 'date:2026 genre~progressive'
	columns: [Column{'', false}, Column{'', false}, Column{'Grouping', false}, Column{'Track', false},
		Column{'Artist', false}, Column{'Title', false}, Column{'Date', false}, Column{'Genre', false},
		Column{'Duration', true}, Column{'Tracks', true}, Column{'Listened', false}, Column{'', false},
		Column{'', false}]
}

const tracks_page = Page{
	noun:    'tracks'
	schema:  track_filter
	example: 'artist~aly mixes>1'
	columns: [Column{'', false}, Column{'Artist', false}, Column{'Title', false},
		Column{'Version', false}, Column{'Mixes', true}]
}

const artists_page = Page{
	noun:    'artists'
	schema:  artist_filter
	example: 'mixes>0 name~fila'
	columns: [Column{'', false}, Column{'Name', false}, Column{'Mixes', true}, Column{'Tracks', true},
		Column{'Notes', false}]
}

const groupings_page = Page{
	noun:    'groupings'
	schema:  grouping_filter
	example: 'mixes>10 latest>=2026'
	columns: [Column{'', false}, Column{'', false}, Column{'Name', false}, Column{'Earliest', false},
		Column{'Latest', false}, Column{'Mixes', true}, Column{'Listened', true},
		Column{'Tracks', true}, Column{'Size', true}, Column{'Notes', false}]
}

const genres_page = Page{
	noun:    'genres'
	schema:  genre_filter
	example: 'name~progressive mixes>1'
	columns: [Column{'', false}, Column{'Name', false}, Column{'Mixes', true},
		Column{'Listened', true}, Column{'Size', true}]
}

const tracklists_page = Page{
	noun:    'tracklists'
	schema:  tracklist_filter
	example: 'artist~aly length>7:00'
	columns: [Column{'', false}, Column{'', false}, Column{'Artist', false}, Column{'Title', false},
		Column{'Version', false}, Column{'Length', true}, Column{'Notes', false}]
}

const pages = [genres_page, groupings_page, artists_page, mixes_page, tracklists_page, tracks_page]

// page_of_kind is the page for a kind of view, such as "mixes".
fn page_of_kind(kind string) ?Page {
	for page in pages {
		if page.noun == kind {
			return page
		}
	}

	return none
}

// at is the page at the path of a view.
fn (page Page) at(path string) Page {
	return Page{
		...page
		path: path
	}
}

// Tabs is the views of the app, which are its tabs.
struct Tabs {
	views []View
	// counts is how many things each view has, by its ID. It doesn't have the
	// views that couldn't be counted.
	counts map[string]int
	// address is the host and port of the app for the bookmarklet, which is
	// left out without it.
	address string
}

// message is a page that only says something, such as what went wrong.
fn (t Tabs) message(title string, text string) string {
	return t.shell(title, '', '', '<p class="status">${esc(text)}</p>')
}

// bookmarklet is the address of a bookmark that sends the page that it's used
// on to the app, in a form so that the browser goes to the answer.
fn (t Tabs) bookmarklet() string {
	return 'javascript:(function(){var f=document.createElement("form");f.method="post";f.action="http://${t.address}/import";f.acceptCharset="utf-8";function a(n,v){var i=document.createElement("textarea");i.name=n;i.value=v;f.appendChild(i)}a("url",location.href);a("html",document.documentElement.outerHTML);f.style.display="none";document.body.appendChild(f);f.submit()})()'
}

// page is the page of a kind at the view that a link to that kind goes to. It
// has no path if there is no view of that kind, so there is nothing to link to.
fn (t Tabs) page(kind string) Page {
	page := page_of_kind(kind) or { return Page{} }
	view := target_view(t.views, kind) or { return page }

	return page.at(view.path())
}

// Linker makes the links of a page that add a term to its filter.
struct Linker {
	// path is where the page is.
	path   string
	schema FilterSchema
	// base is the filter now, which is already in parentheses if it needs them.
	base string
}

// start parses the filter of a page. A filter that is "a or b" at the top needs
// parentheses for a link to add a term to it, so that the term applies to all
// of it.
fn (page Page) start(query string) !(Filter, Linker) {
	filter := parse_filter([query], page.schema)!
	base := query.trim_space()

	return filter, Linker{
		path:   page.path
		schema: page.schema
		base:   if filter.kind == .or { '(${base})' } else { base }
	}
}

// view_page is a view: what matches the filter (or everything) in a table,
// which is the same as the command of its kind, such as "turnip mixes".
fn (app App) view_page(tabs Tabs, view View, query string) string {
	kind_page := page_of_kind(view.kind) or { return '"${esc(view.kind)}" is not a type of tab' }
	page := kind_page.at(view.path())
	filter, linker := page.start(query) or { return tabs.render(page, view, query, err.msg(), []) }
	rows := app.rows(tabs, view.kind, filter, linker) or {
		return tabs.render(page, view, query, err.msg(), [])
	}

	return tabs.render(page, view, query, '', rows)
}

// rows is the rows of the table for what matches a filter.
fn (app App) rows(tabs Tabs, kind string, filter Filter, linker Linker) ![]string {
	return match kind {
		'genres' { app.genres_rows(tabs, filter)! }
		'groupings' { app.groupings_rows(tabs, filter)! }
		'artists' { app.artists_rows(tabs, filter)! }
		'mixes' { app.mixes_rows(tabs, filter, linker)! }
		'tracklists' { app.tracklists_rows(filter, linker)! }
		'tracks' { app.tracks_rows(tabs, filter, linker)! }
		else { error('"${kind}" is not a type of tab') }
	}
}

// count_matching is how many things of a kind match a filter.
fn (app App) count_matching(kind string, filter Filter) !int {
	return match kind {
		'genres' { find_genres(app.db_path, filter)!.len }
		'groupings' { find_groupings(app.db_path, filter)!.len }
		'artists' { find_artists(app.db_path, filter)!.len }
		'mixes' { find_mixes(app.db_path, filter)!.len }
		'tracklists' { find_tracklists(app.db_path, filter)!.len }
		'tracks' { find_tracks(app.db_path, filter)!.len }
		else { error('"${kind}" is not a type of tab') }
	}
}

fn (app App) mixes_rows(tabs Tabs, filter Filter, linker Linker) ![]string {
	// Where the edit page goes back to: the view with its filter.
	here := urllib.query_escape(if linker.base == '' {
		linker.path
	} else {
		'${linker.path}?q=${urllib.query_escape(linker.base)}'
	})
	mut rows := []string{}
	for mix in find_mixes(app.db_path, filter)! {
		// The tracks of the mix are its tracklist.
		tracks := if mix.tracks == '' {
			''
		} else {
			count_link(tabs.page('tracklists'), 'mix_id', mix.id, mix.tracks.int())
		}
		rows << '<tr>
<td class="cover">${cover_html(mix.cover)}</td>
<td class="love">${love_html(mix.love)}</td>
<td>${linker.link('grouping', mix.grouping)}</td>
<td>${esc(mix.track)}</td>
<td>${linker.name('artist', mix.artist)}</td>
<td class="title">${linker.link('title', mix.title)}</td>
<td>${linker.link('date', mix.date)}</td>
<td>${linker.link('genre', mix.genre)}</td>
<td class="number">${format_duration(mix.minutes)}</td>
<td class="number">${tracks}</td>
<td>${esc(mix.listened)}</td>
<td class="find"><a href="/mixes/${mix.id}/edit?from=${here}" title="Change the mix">Edit</a></td>
<td class="find"><a href="/mixes/${mix.id}/find" target="_blank" title="Find the tracklist of the mix on 1001Tracklists, to set its title with the bookmark">Find</a></td>
</tr>'
	}

	return rows
}

// love_html is a heart for what is loved.
fn love_html(love bool) string {
	return if love { '<span title="Loved">❤️</span>' } else { '' }
}

// cover_html is the image of a cover, or nothing if there isn't one.
fn cover_html(id string) string {
	if !is_cover_id(id) {
		return ''
	}

	return '<img src="/covers/${id}" alt="" width="40" height="40" loading="lazy">'
}

fn (app App) tracks_rows(tabs Tabs, filter Filter, linker Linker) ![]string {
	mut rows := []string{}
	for track in find_tracks(app.db_path, filter)! {
		rows << '<tr>
<td class="love">${love_html(track.love)}</td>
<td>${linker.name('artist', track.artist)}</td>
<td class="title">${linker.name('title', track.title)}</td>
<td>${version_html(track.version)}</td>
<td class="number">${count_link(tabs.page('tracklists'), 'track_id', track.id, track.mixes)}</td>
</tr>'
	}

	return rows
}

fn (app App) artists_rows(tabs Tabs, filter Filter) ![]string {
	mut rows := []string{}
	for artist in find_artists(app.db_path, filter)! {
		rows << '<tr>
<td class="love">${love_html(artist.love)}</td>
<td class="title">${esc(artist.name)}</td>
<td class="number">${count_link(tabs.page('mixes'), 'artist', artist.name, artist.mixes)}</td>
<td class="number">${count_link(tabs.page('tracks'), 'artist', artist.name, artist.tracks)}</td>
<td>${esc(artist.notes)}</td>
</tr>'
	}

	return rows
}

fn (app App) tracklists_rows(filter Filter, linker Linker) ![]string {
	mut rows := []string{}
	for entry in find_tracklists(app.db_path, filter)! {
		rows << '<tr>
<td class="cover">${cover_html(entry.mix.cover)}</td>
<td class="love">${love_html(entry.love)}</td>
<td>${linker.name('artist', entry.track.artist)}</td>
<td class="title">${linker.name('title', entry.track.title)}</td>
<td>${version_html(entry.track.version)}</td>
<td class="number">${format_short_duration(entry.length)}</td>
<td>${esc(entry.notes)}</td>
</tr>'
	}

	return rows
}

fn (app App) genres_rows(tabs Tabs, filter Filter) ![]string {
	mut rows := []string{}
	for genre in find_genres(app.db_path, filter)! {
		name := if genre.name == '' { '<i>${no_genre}</i>' } else { esc(genre.name) }
		rows << '<tr>
<td class="love">${love_html(genre.love)}</td>
<td class="title">${name}</td>
<td class="number">${count_link(tabs.page('mixes'), 'genre', genre.name, genre.mixes)}</td>
<td class="number">${genre.listened}</td>
<td class="number">${format_size(genre.size)}</td>
</tr>'
	}

	return rows
}

fn (app App) groupings_rows(tabs Tabs, filter Filter) ![]string {
	mixes := tabs.page('mixes')
	mut rows := []string{}
	for grouping in find_groupings(app.db_path, filter)! {
		name := if grouping.name == '' { '<i>${no_grouping}</i>' } else { esc(grouping.name) }
		rows << '<tr>
<td class="cover">${cover_html(grouping.cover)}</td>
<td class="love">${love_html(grouping.love)}</td>
<td class="title">${page_link(mixes, 'grouping', grouping.name, name)}</td>
<td>${esc(grouping.earliest)}</td>
<td>${esc(grouping.latest)}</td>
<td class="number">${count_link(mixes, 'grouping', grouping.name, grouping.mixes)}</td>
<td class="number">${grouping.listened}</td>
<td class="number">${grouping.tracks}</td>
<td class="number">${format_size(grouping.size)}</td>
<td>${esc(grouping.notes)}</td>
</tr>'
	}

	return rows
}

// count_link is how many mixes or tracks an artist or a grouping has, which
// links to those on their page. field is what they are on that page.
fn count_link(page Page, field string, name string, count int) string {
	if count == 0 {
		return '0'
	}

	return page_link(page, field, name, count.str())
}

// page_link is content (which is HTML) that links to what has a name in a field
// on another page. Without a name it's the ones that don't have the field. It's
// only the content if there is no view of that page to link to.
fn page_link(page Page, field string, name string, content string) string {
	if page.path == '' {
		return content
	}
	term := if name == '' {
		'${field}:'
	} else {
		filter_term(page.schema, field, name) or { return content }
	}

	return '<a href="${page.path}?q=${urllib.query_escape(term)}" title="${esc(term)}">${content}</a>'
}

// counts is how many of each kind there are in the database.
fn (app App) counts() !map[string]int {
	mut db := open_db(app.db_path)!
	defer {
		db.close()
	}

	mut counts := map[string]int{}
	for noun, table in {
		'mixes':      'files'
		'tracks':     'tracks'
		'artists':    'artists'
		'groupings':  'groupings'
		'tracklists': 'tracklists'
	} {
		for row in db.query('SELECT COUNT(*) AS n FROM ${table}')! {
			counts[noun] = int(row.get('N')!.int_value())
		}
	}

	// There is no table of the genres.
	counts['genres'] = all_genres(mut db)!.len

	return counts
}

// view_counts is how many things match the filter of each view, by its ID. A
// view that can't be counted (such as when its filter is no longer one) isn't
// in it.
fn (app App) view_counts(views []View) map[string]int {
	totals := app.counts() or { return map[string]int{} }
	mut counts := map[string]int{}
	for view in views {
		if view.query == '' {
			if view.kind in totals {
				counts[view.id] = totals[view.kind]
			}
			continue
		}
		page := page_of_kind(view.kind) or { continue }
		filter := parse_filter([view.query], page.schema) or { continue }
		counts[view.id] = app.count_matching(view.kind, filter) or { continue }
	}

	return counts
}

// shell is the HTML of a page of the app: the tabs, what is under them in the
// header, and the content. The tab of the current view has a menu to change
// it, and after the tabs is a menu that adds a view of a type.
fn (t Tabs) shell(title string, current string, header string, content string) string {
	mut links := []string{}
	for view in t.views {
		count := if view.id in t.counts { ' <span>(${t.counts[view.id]})</span>' } else { '' }
		link := '<a href="${view.path()}">${esc(view.name)}${count}</a>'
		links << if view.id == current {
			'<div class="current">${link}${t.menu(view)}</div>'
		} else {
			link
		}
	}
	bookmark := if t.address == '' {
		''
	} else {
		'<a class="bookmarklet" href="${esc(t.bookmarklet())}" title="Drag this to the bookmarks bar. On a tracklist of 1001Tracklists, it sends the page to turnip." onclick="alert(&#34;Drag this to the bookmarks bar. Then use Find on a mix, open its tracklist on 1001Tracklists, and use the bookmark there.&#34;); return false">Send to turnip</a>'
	}
	types := view_kinds.map('<button class="item" type="submit" name="type" value="${it}">${it.capitalize()}</button>').join('\n')

	return '<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(title)} - turnip</title>
<style>${app_css}</style>
</head>
<body>
<header>
<nav>
<h1><a href="https://github.com/elliotchance/turnip">🫜 turnip</a></h1>
${links.join('\n')}
<details class="menu add">
<summary title="Add a tab">+</summary>
<div>
<form method="post" action="/views">
${types}
</form>
</div>
</details>
${bookmark}
</nav>
${header}
</header>
<main>
${content}
</main>
<script>${app_js}</script>
</body>
</html>
'
}

// menu is the menu of the tab of a view: to rename it, to make it the main
// one, and to close it (unless it is the only one, as there is always a tab).
fn (t Tabs) menu(view View) string {
	main_item := if view.is_main {
		'<span class="item">Main tab</span>'
	} else {
		'<form method="post" action="${view.path()}/main"><button class="item" type="submit">Set as main tab</button></form>'
	}
	close_item := if t.views.len > 1 {
		'<form method="post" action="${view.path()}/remove" onsubmit="return confirm(&#34;Close this tab?&#34;)"><button class="item" type="submit">Close</button></form>'
	} else {
		''
	}

	return '<details class="menu">
<summary title="Tab menu">▾</summary>
<div>
<form method="post" action="${view.path()}/rename" data-name="${esc(view.name)}" onsubmit="return renameTab(this)"><input type="hidden" name="name"><button class="item" type="submit">Rename…</button></form>
${main_item}
${close_item}
</div>
</details>'
}

// app_js asks for the new name of a tab, keeps a menu inside the window, and
// closes a menu when there is a click outside of it.
const app_js = '
function renameTab(form) {
	var name = prompt("Name of the tab", form.dataset.name);
	if (!name || !name.trim()) return false;
	form.elements["name"].value = name;
	return true;
}
// A menu that would go past the right of the window opens to the left.
document.addEventListener("toggle", function (event) {
	var menu = event.target;
	if (!menu.matches || !menu.matches("details.menu") || !menu.open) return;
	var list = menu.querySelector("div");
	list.classList.remove("left");
	if (list.getBoundingClientRect().right > document.documentElement.clientWidth) {
		list.classList.add("left");
	}
}, true);
document.addEventListener("click", function (event) {
	document.querySelectorAll("details.menu[open]").forEach(function (menu) {
		if (!menu.contains(event.target)) menu.open = false;
	});
});
'

// render is the HTML of a view with its rows, or with the problem that there
// was with the filter. query is the filter that is shown, which is not the one
// of the view after it is changed in the page. "Save" makes it the one of the
// view.
fn (t Tabs) render(page Page, view View, query string, problem string, rows []string) string {
	status := if problem != '' {
		'<p class="problem">${esc(problem)}</p>'
	} else if query.trim_space() == '' {
		'<p class="status">${rows.len} ${page.noun}</p>'
	} else {
		'<p class="status">${rows.len} ${page.noun} match</p>'
	}

	// A filter that isn't the one of the view can go back to it.
	clear := if query.trim_space() != view.query {
		'<a class="clear" href="${page.path}">${if view.query == '' { 'Clear' } else { 'Reset' }}</a>'
	} else {
		''
	}
	head := page.columns.map(if it.number {
		'<th class="number">${it.title}</th>'
	} else {
		'<th>${it.title}</th>'
	}).join('')

	return t.shell(view.name, view.id, '<form method="get" action="${page.path}">
<input type="search" name="q" value="${esc(query)}" placeholder="Filter ${page.noun}, such as: ${esc(page.example)}" autofocus autocomplete="off" spellcheck="false">
<button type="submit">Filter</button>
<button class="plain" type="submit" formmethod="post" formaction="${page.path}/save" title="Keep this filter for the tab">Save</button>
${clear}
</form>
<details>
<summary>How to filter</summary>
<table class="help">
<tr><td><code>field:value</code></td><td>The field is exactly the value</td></tr>
<tr><td><code>field~value</code></td><td>The field contains the value</td></tr>
<tr><td><code>field!:value</code> <code>field!~value</code></td><td>The opposite of those</td></tr>
<tr><td><code>field:from..to</code></td><td>A range of a date, number or time, where either end can be left out</td></tr>
<tr><td><code>field&gt;value</code></td><td>Also <code>&gt;=</code>, <code>&lt;</code> and <code>&lt;=</code></td></tr>
<tr><td><code>field:</code></td><td>The field has no value</td></tr>
<tr><td><code>word</code></td><td>Any of ${page.schema.any_fields.map('<code>${it}</code>').join(' ')} contains the word</td></tr>
<tr><td><code>a b</code> <code>a or b</code> <code>not a</code> <code>(a or b) c</code></td><td>Combine terms. A value with a space goes in double quotes.</td></tr>
</table>
<p>The fields are ${page.schema.fields.keys().map('<code>${it}</code>').join(' ')}.</p>
</details>',
		'${status}
<table class="rows">
<thead>
<tr>${head}</tr>
</thead>
<tbody>
${rows.join('\n')}
</tbody>
</table>')
}

// filter_term is the term for a field being exactly a value, such as
// artist:"Above & Beyond". It's none if the value can't be written in a filter.
fn filter_term(schema FilterSchema, field string, value string) ?string {
	// There is no way to have a double quote in a value.
	if value == '' || value.contains('"') {
		return none
	}
	// A date that isn't a year, month or day isn't a value for "=".
	if schema.fields[field] == .date {
		date_period(value) or { return none }
	}
	if value.contains_any(' \t()') {
		return '${field}:"${value}"'
	}

	return '${field}:${value}'
}

// name is the link of an artist or a title. One that isn't known is shown as
// "ID" in italics, which links to all of those.
fn (l Linker) name(field string, value string) string {
	if value == '' {
		return l.term_link('${field}:', '<i>${unknown_name}</i>')
	}

	return l.link(field, value)
}

// version_html is a version, with the "ID" of one that isn't known in italics.
fn version_html(version string) string {
	rest := unknown_version(version) or { return esc(version) }

	return '<i>${unknown_name}</i>${esc(rest)}'
}

// link is a value that links to the filter with the term for it added.
fn (l Linker) link(field string, value string) string {
	term := filter_term(l.schema, field, value) or { return esc(value) }

	return l.term_link(term, esc(value))
}

// term_link is HTML that links to the filter with a term added.
fn (l Linker) term_link(term string, content string) string {
	// The term is already in the filter when the same link was followed before.
	query := if l.base == '' {
		term
	} else if ' ${l.base} '.contains(' ${term} ') {
		l.base
	} else {
		'${l.base} ${term}'
	}

	return '<a href="${l.path}?q=${urllib.query_escape(query)}" title="${esc(term)}">${content}</a>'
}

const app_css = '
:root {
	color-scheme: light dark;
	--bg: #fbfaf8;
	--fg: #1f1d1a;
	--muted: #6f6a62;
	--line: #e4e0d8;
	--accent: #7a3e9d;
	--field: #ffffff;
	--stripe: #f4f1eb;
	--problem: #b3261e;
}
@media (prefers-color-scheme: dark) {
	:root {
		--bg: #17161a;
		--fg: #ebe8e2;
		--muted: #9a958c;
		--line: #2e2c33;
		--accent: #c79be0;
		--field: #201f25;
		--stripe: #1d1c21;
		--problem: #f2b8b5;
	}
}
* { box-sizing: border-box; }
body {
	margin: 0;
	background: var(--bg);
	color: var(--fg);
	font: 14px/1.45 system-ui, -apple-system, "Segoe UI", sans-serif;
}
header {
	position: sticky;
	top: 0;
	/* Above what scrolls under it. */
	z-index: 5;
	background: var(--bg);
	border-bottom: 1px solid var(--line);
	padding: 6px 24px 10px;
}
nav {
	display: flex;
	/* There can be more tabs than fit in the window. */
	flex-wrap: wrap;
	align-items: flex-end;
	margin: 0 -24px 12px;
	padding: 0 24px;
	border-bottom: 1px solid var(--line);
}
nav a {
	padding: 8px 16px;
	margin-bottom: -1px;
	color: var(--muted);
	text-decoration: none;
	white-space: nowrap;
	border: 1px solid transparent;
	border-bottom: 0;
	border-radius: 6px 6px 0 0;
}
nav a:hover { color: var(--fg); }
/* The bookmark for the bookmarks bar, at the right of the tabs. */
nav a.bookmarklet { margin-left: auto; padding-right: 0; font-size: 13px; cursor: grab; }
nav h1 a, nav h1 a:hover { padding: 0; border: 0; color: inherit; }
nav h1 a:hover { text-decoration: underline; }
nav a span { color: var(--muted); font-weight: 400; font-variant-numeric: tabular-nums; }
/* The tab of the current view, which has its menu in it. */
nav .current {
	display: flex;
	align-items: center;
	margin-bottom: -1px;
	background: var(--bg);
	border: 1px solid var(--line);
	border-bottom: 1px solid var(--bg);
	border-radius: 6px 6px 0 0;
	box-shadow: inset 0 2px 0 var(--accent);
}
nav .current > a { margin: 0; padding-right: 4px; border: 0; color: var(--fg); font-weight: 600; }
/* A menu of the tabs, which opens under what it is for. */
details.menu { position: relative; margin: 0; font-size: 14px; }
details.menu summary { padding: 8px 12px; list-style: none; color: var(--muted); }
details.menu summary::-webkit-details-marker { display: none; }
details.menu summary:hover { color: var(--fg); }
nav .current details.menu summary { padding: 8px 10px 8px 4px; }
details.menu > div {
	position: absolute;
	top: 100%;
	left: 0;
	z-index: 10;
	min-width: 170px;
	padding: 4px;
	background: var(--field);
	border: 1px solid var(--line);
	border-radius: 6px;
	box-shadow: 0 6px 18px rgba(0, 0, 0, 0.18);
}
details.menu > div.left { left: auto; right: 0; }
details.menu form { display: block; }
details.menu .item {
	display: block;
	width: 100%;
	padding: 6px 10px;
	font: inherit;
	text-align: left;
	white-space: nowrap;
	color: var(--fg);
	background: transparent;
	border: 0;
	border-radius: 4px;
}
details.menu button.item:hover { background: var(--stripe); }
details.menu span.item { color: var(--muted); }
h1 {
	margin: 0 18px 0 0;
	padding: 8px 0;
	font-size: 15px;
	font-weight: 650;
	letter-spacing: 0.02em;
	color: var(--accent);
}
form { display: flex; gap: 8px; align-items: center; }
input[type=search] {
	flex: 1;
	min-width: 0;
	padding: 8px 10px;
	font: 14px ui-monospace, "SF Mono", Menlo, Consolas, monospace;
	color: var(--fg);
	background: var(--field);
	border: 1px solid var(--line);
	border-radius: 6px;
}
input[type=search]:focus { outline: 2px solid var(--accent); outline-offset: -1px; }
button {
	padding: 8px 14px;
	font: inherit;
	color: var(--bg);
	background: var(--accent);
	border: 0;
	border-radius: 6px;
	cursor: pointer;
}
a.clear { color: var(--muted); }
button.plain {
	padding: 7px 14px;
	color: var(--fg);
	background: transparent;
	border: 1px solid var(--line);
}
button.plain:hover { border-color: var(--muted); }
details { margin-top: 8px; color: var(--muted); font-size: 13px; }
summary { cursor: pointer; width: fit-content; }
table.help { margin: 8px 0; border-collapse: collapse; }
table.help td { padding: 2px 16px 2px 0; vertical-align: top; }
code {
	font: 12.5px ui-monospace, "SF Mono", Menlo, Consolas, monospace;
	color: var(--fg);
}
main { padding: 8px 0 32px; overflow-x: auto; }
.status { color: var(--muted); margin: 8px 24px; }
.problem { color: var(--problem); margin: 8px 24px; }
table.rows { border-collapse: collapse; width: 100%; }
table.rows th {
	text-align: left;
	font-size: 12px;
	font-weight: 600;
	color: var(--muted);
	text-transform: uppercase;
	letter-spacing: 0.04em;
	border-bottom: 1px solid var(--line);
}
table.rows th { padding: 6px 12px 6px 0; white-space: nowrap; }
/* Every row is as high as a cover, in the lists that have no covers as well. */
table.rows td { height: 40px; padding: 0 12px 0 0; white-space: nowrap; }
table.rows th:first-child, table.rows td:first-child { padding-left: 24px; }
table.rows th:last-child, table.rows td:last-child { padding-right: 24px; }
table.rows tbody tr:nth-child(even) { background: var(--stripe); }
table.rows td { border-bottom: 1px solid var(--line); }
table.rows .number { text-align: right; font-variant-numeric: tabular-nums; }
table.rows td.title { font-weight: 550; }
table.rows td.find { width: 1px; }
table.rows td.find a { font-size: 13px; color: var(--muted); }
/* The page that changes a mix. */
.edit { max-width: 960px; margin: 16px 24px; }
.edit h2 { margin: 0 0 12px; font-size: 18px; }
.edit .status, .edit .problem { margin: 8px 0; }
pre.command, pre.problem {
	margin: 8px 0 16px;
	padding: 10px 12px;
	font: 13px ui-monospace, "SF Mono", Menlo, Consolas, monospace;
	white-space: pre-wrap;
	word-break: break-word;
	background: var(--field);
	border: 1px solid var(--line);
	border-radius: 6px;
}
.edit form { flex-direction: column; align-items: stretch; gap: 12px; }
.edit fieldset {
	display: flex;
	flex-direction: column;
	gap: 10px;
	margin: 0;
	padding: 8px 16px 16px;
	border: 1px solid var(--line);
	border-radius: 6px;
}
table.about { border-collapse: collapse; }
table.about th { width: 122px; padding: 3px 12px 3px 0; text-align: left; font-weight: 400; vertical-align: top; white-space: nowrap; }
table.about td { padding: 3px 0; color: var(--muted); overflow-wrap: anywhere; }
.edit legend { padding: 0 6px; font-weight: 600; }
.edit fieldset .status { margin: 0 0 4px; font-size: 13px; }
.edit fieldset code { word-break: break-all; }
.edit .field { display: flex; align-items: center; gap: 12px; }
.edit .field label, .edit .field .label { width: 110px; flex: none; }
.edit .field .now { width: 32%; flex: none; color: var(--muted); overflow-wrap: anywhere; }
.edit .field.head { font-size: 12px; font-weight: 600; text-transform: uppercase; letter-spacing: 0.04em; color: var(--muted); }
.edit .field.head .to { flex: 1; }
.edit .field input[type=text], .edit .field select {
	flex: 1;
	min-width: 0;
	padding: 8px 10px;
	font: inherit;
	color: var(--fg);
	background: var(--field);
	border: 1px solid var(--line);
	border-radius: 6px;
}
.edit .field select { flex: none; }
.edit .field :disabled { opacity: 0.5; }
.edit .buttons { display: flex; gap: 8px; margin-top: 8px; }
button:disabled { opacity: 0.5; cursor: default; }
form.search { margin: 8px 24px; flex-direction: column; align-items: flex-start; }
form.search .status { margin: 8px 0; }
/* A cover has no space around it: it is against the left of the window and the
   rows above and below. */
table.rows td.cover { width: 40px; padding: 0; line-height: 0; border-bottom: 0; }
table.rows td.cover + td { padding-left: 12px; }
table.rows td.love { width: 1px; padding-right: 8px; }
table.rows td.cover img { display: block; object-fit: cover; background: var(--stripe); }
table.rows td a { color: inherit; text-decoration: none; }
table.rows td a:hover { color: var(--accent); text-decoration: underline; }
'
