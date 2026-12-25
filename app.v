module main

import encoding.html
import json2
import net
import net.urllib
import sync as stdsync
import time
import os
import rand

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
	// pending_from is the view that the edit page of that mix was opened from,
	// which it goes back to.
	pending_from string
	// address is the host and port that the app was started with.
	address string
	// sent_pages are the pages of tracklists that the bookmarklet sent, by the
	// ID of the mix that each is for, which are kept when the edit page that
	// they filled in is saved (see import_page).
	sent_pages map[string]string
	// saves are what saving a form runs, by their IDs, until the page that
	// runs it (see App.start_save) is loaded, which is only once.
	saves map[string]PendingSave
	// saved are where the page of each save that has run goes back to, by its
	// ID, so that reloading it (or going back to it) says so rather than
	// saving again.
	saved map[string]string
}

// PendingSave is a save of a form that runs (with its progress) when the page
// that a form goes to after it's posted is loaded (see App.start_save).
struct PendingSave {
	run fn (mut conn net.TcpConn) @[required]
	// back is where the page goes when it's loaded again after it ran.
	back string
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
	// stream writes the body as it goes, in place of body, for a page that
	// shows what is happening (see App.stream_save).
	stream fn (mut conn net.TcpConn) = unsafe { nil }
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
	mut headers := map[string]string{}
	for line in head.split('\r\n') {
		if line.to_lower().starts_with('content-length:') {
			body_len = line.all_after(':').trim_space().int()
		}
		if line.to_lower().starts_with('host:') && is_host(line.all_after(':').trim_space()) {
			host = line.all_after(':').trim_space()
		}
		if line.contains(':') {
			headers[line.all_before(':').trim_space().to_lower()] = line.all_after(':').trim_space()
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
	} else if refused := app.refused(parts[0], parts[1].all_before('?'), headers) {
		plain_response('403 Forbidden', refused)
	} else {
		app.database.lock()
		answer := app.handle(parts[0], parts[1], body, host)
		// What is streamed uses the database too, so it's written before the
		// next request can.
		if answer.stream != unsafe { nil } {
			conn.write_string('HTTP/1.1 ${answer.status}\r\n' +
				'Content-Type: ${answer.content_type}\r\n' + 'Cache-Control: no-store\r\n' +
				'Connection: close\r\n\r\n') or {}
			if parts[0] != 'HEAD' {
				answer.stream(mut conn)
			}
			app.database.unlock()
			return
		}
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

// refused is why a request is refused, or none for one that the app answers.
// Any page of the browser can send a request to the app, so only the app's own
// pages can change anything (and the bookmarklet can send a tracklist), and
// only a request to the app's own address is answered, which stops a site
// whose name was made to be the address of the app (DNS rebinding) from
// reading it.
fn (app App) refused(method string, path string, headers map[string]string) ?string {
	host := headers['host'] or { '' }
	if host != '' && !app.is_own_host(host) {
		return '${host} is not the address of turnip'
	}
	site := headers['sec-fetch-site'] or { '' }
	origin := headers['origin'] or { '' }
	from_tracklists := origin != '' && is_tracklists_url(origin)
	if method == 'POST' {
		// A browser says where a form that is posted is from.
		if path == '/import' && from_tracklists {
			return none
		}
		if origin != '' && !app.is_own_origin(origin) {
			return 'a form from ${origin} can not change turnip'
		}
		if origin == '' && site == 'cross-site' {
			return 'a form from another site can not change turnip'
		}
		return none
	}
	// Another site can link to a page of the app, but it can't load one in
	// itself (such as an image that is a page that changes something).
	if site == 'cross-site' && (headers['sec-fetch-mode'] or { '' }) != 'navigate' {
		return 'another site can not use turnip'
	}

	return none
}

// is_own_host is if the Host of a request is the address of the app: its own,
// or the computer that it's on (such as localhost:8080).
fn (app App) is_own_host(host string) bool {
	name := if host.starts_with('[') {
		host.all_before(']') + ']'
	} else {
		host.all_before(':')
	}.to_lower()
	own := if app.address.starts_with('[') {
		app.address.all_before(']') + ']'
	} else {
		app.address.all_before_last(':')
	}.to_lower()

	if name in ['localhost', '127.0.0.1', '[::1]'] || name.ends_with('.localhost') || name == own {
		return true
	}
	// An app that every computer of the network can reach is reached by its
	// address, or by the name of the computer, which a site can't be.
	if own in ['0.0.0.0', '[::]'] {
		return name.starts_with('[') || name.bytes().all(it.is_digit() || it == `.`)
			|| !name.contains('.') || name.ends_with('.local')
	}

	return false
}

// is_own_origin is if the Origin of a request is a page of the app.
fn (app App) is_own_origin(origin string) bool {
	url := urllib.parse(origin) or { return false }

	return url.scheme == 'http' && app.is_own_host(url.host)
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
//   GET  /views/<id>         a view, with its query or the one in "q", which
//                            becomes its query with "run" if it runs
//   POST /views              adds a view of a type
//   GET  /views/new?type=    adds a view of a type with a name and a query (q),
//                            such as from a jump (see jump_address)
//   POST /views/<id>/rename  changes the name of a view
//   POST /views/<id>/main    makes a view the main one
//   POST /views/<id>/remove  removes a view
//   GET  /mixes/<id>/find    searches for the tracklist of a mix on the site
//   GET  /edit/<type>?key=   the form that changes one of a type
//   GET  /edit/<type>?q=     the form that changes all of a type that a query lists
//                            (either can have set-<field>=<value> to start a
//                            field checked with that value)
//   POST /edit/<type>        changes it, by running the command for it (on
//                            the page of /saving/<id>, see start_save)
//   POST /loved              loves something or not, by running the command for it
//   POST /listened           changes the listens of a mix, by running the command for it
//   POST /import             the page of a tracklist, from the bookmarklet
//   GET  /settings           the settings
//   POST /settings           changes the settings, by running the command for it
//   GET  /settings/preview   where the files would be moved to with a root
//                            directory and a file name that aren't saved
//   GET  /organize?q=        where turnip organize would move the mixes that a
//                            query lists
//   POST /organize           moves them, by running the command for it (on
//                            the page of /saving/<id>)
//   GET  /saving/<id>        runs a save of a form once, with its progress
//   GET  /covers/<id>        the image of a cover
//   GET  /search?q=         the first mixes that have every word (see
//                            search_mixes), as the list under the search box
//   GET  /cover-preview?source=
//                            the image that a cover would be set to by a file
//                            or an address (see cover_image)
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

	if url.path == '/cover-preview' {
		image := cover_image(url.query().get('source') or { '' }) or {
			return plain_response('404 Not Found', err.msg())
		}

		return Response{
			content_type: image_mime_type(image) or { 'application/octet-stream' }
			body:         image.bytestr()
		}
	}

	if url.path == '/search' && method != 'POST' {
		query := url.query()
		text := query.get('q') or { '' }
		matches := search_mixes(app.db_path, text, search_limit) or {
			return plain_response('500 Internal Server Error', err.msg())
		}

		return Response{
			body: matches_html(matches, text, query.get('from') or { '' })
		}
	}

	views := find_views(app.db_path) or {
		return plain_response('500 Internal Server Error', err.msg())
	}
	tabs := Tabs{
		views:   views
		counts:  view_counts(views)
		address: host
	}
	if method == 'POST' {
		return app.post(tabs, url.path, body)
	}
	if url.path.starts_with('/saving/') {
		return app.run_save(tabs, url.path.all_after('/saving/'))
	}
	if url.path == '/edit/mixes/path' {
		// Where the mix of an edit page would be moved to with the fields that
		// it has checked (see path_section).
		query := url.query()
		mut values := map[string]string{}
		for field in edit_fields(find_fields(app.db_path, mixes_kind)) {
			if value := query.get('set-${field.short_name()}') {
				values[field.short_name()] = value
			}
		}
		_, to := mix_paths(app.db_path, query.get('key') or { '' }, values) or {
			return plain_response('400 Bad Request', err.msg())
		}

		return plain_response('200 OK', to)
	}
	if url.path.starts_with('/edit/') {
		kind := kind_of(url.path.all_after('/edit/')) or {
			return plain_response('404 Not Found', 'not found')
		}

		query := url.query()
		edited := EditTarget{
			key:   query.get('key') or { '' }
			query: query_text(query.get('q') or { '' })
		}
		// A field can start checked with a value, such as the title from a
		// tracklist.
		mut enabled := map[string]string{}
		for field in edit_fields(find_fields(app.db_path, kind)) {
			if value := query.get('set-${field.short_name()}') {
				enabled[field.short_name()] = value
			}
		}

		return app.edit_page(tabs, kind, edited, query.get('from') or { '' }, enabled,
			'')
	}
	if url.path.starts_with('/mixes/') && url.path.ends_with('/find') {
		return app.find_tracklist(tabs, url.path.all_after('/mixes/').all_before('/find'),
			url.query().get('from') or { '' })
	}
	if url.path == '/settings' {
		return app.settings_page(tabs, map[string]string{}, '')
	}
	if url.path == '/organize' {
		query := url.query()
		return app.organize_page(tabs, query_text(query.get('q') or { '' }), query.get('from') or {
			''
		}, '')
	}
	if url.path == '/settings/preview' {
		query := url.query()

		return Response{
			body: file_name_preview(app.db_path, query.get(root_dir_setting) or { '' }, query.get(file_name_setting) or {
				''
			})
		}
	}
	if url.path == '/views/new' {
		// A new view of a kind (from a jump, see jump_address), by the same
		// command as from a shell.
		params := url.query()
		mut sets := [SetArg{'name', params.get('name') or { '' }}]
		if given := params.get('q') {
			sets << SetArg{'query', given}
		}
		run_turnip(views_command(app.db_path, ['--add', params.get('type') or { '' }], sets)) or {
			return plain_response('400 Bad Request', err.msg())
		}
		added := find_views(app.db_path) or { return plain_response('400 Bad Request', err.msg()) }

		return redirect(added.last().path())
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
			kind := kind_of(view.kind) or { return plain_response('404 Not Found', 'not found') }
			// Without a query in the address it's the query of the view. What
			// isn't a SELECT is the condition of the default query of its kind
			// (see view_query_for), and nothing is all of them.
			given := query_text(url.query().get('q') or { view.query })
			query := view_query_for(app.db_path, kind, given) or { given }
			// The filter of the menu of a column (see column_menu) is the query
			// with the rows where the column has the text, like a link.
			if column := url.query().get('filter_column') {
				text := (url.query().get('filter') or { '' }).trim_space()
				if text == '' || !kind.fields.any(it.name == column) {
					return redirect(query_address(view.path(), query))
				}

				return redirect(query_address(view.path(), filtered_query(query, column, text)))
			}
			// "Run" sends run with the query, which keeps it for the view.
			if (url.query().get('run') or { '' }) != '' {
				return Response{
					body: app.run_page(tabs, view, query)
				}
			}

			return Response{
				body: app.view_page(tabs, view, query)
			}
		}
	}

	return plain_response('404 Not Found', 'not found')
}

// post answers the forms of the app, which change the views.
fn (mut app App) post(tabs Tabs, path string, body string) Response {
	form := urllib.parse_query(body) or { urllib.Values{} }
	if path.starts_with('/edit/') {
		kind := kind_of(path.all_after('/edit/')) or {
			return plain_response('404 Not Found', 'not found')
		}

		return app.save_edit(tabs, kind, form)
	}
	if path in ['/loved', '/listened'] {
		field := path[1..]
		// The same command as from a shell.
		kind := kind_of(form.get('kind') or { '' }) or {
			return plain_response('400 Bad Request', 'not a type')
		}
		given := form.get(field) or { '' }
		value := if field == 'loved' { (given == 'true').str() } else { given }
		// The page sends it in the background (see mark_js), and keeps what
		// it shows, so it only needs to know if it worked.
		background := (form.get('background') or { '' }) == 'true'
		run_turnip(set_command(app.db_path, kind, form.get('key') or { '' }, [
			SetArg{field, value},
		])) or {
			if background {
				return plain_response('500 Internal Server Error', err.msg())
			}
			return Response{
				status: '500 Internal Server Error'
				body:   tabs.message('Not changed', err.msg())
			}
		}
		if background {
			return plain_response('200 OK', 'changed')
		}
		// Only back to a view, as the address is from the form.
		from := form.get('from') or { '' }

		return redirect(if from.starts_with('/views/') { from } else { '/' })
	}
	if path == '/import' {
		// An old bookmark sent what it read instead of the page.
		if _ := form.get('tracklist') {
			return Response{
				status: '400 Bad Request'
				body:   tabs.message('Old bookmark', 'This bookmark is an old one. Drag "Send to turnip" from the edit page of a mix to the bookmarks bar again, and use the new one.')
			}
		}
		return app.import_page(tabs, form.get('page') or { '' })
	}
	if path == '/settings' {
		return app.save_settings(tabs, form)
	}
	if path == '/organize' {
		query := query_text(form.get('q') or { '' })
		from := form.get('from') or { '' }
		command := organize_command(app.db_path, query)

		return app.start_save(if from.starts_with('/views/') { from } else { '/' }, fn [app, tabs, query, from, command] (mut conn net.TcpConn) {
			app.stream_organize(mut conn, tabs, query, from, command)
		})
	}
	if path == '/views' {
		// The same command as from a shell, as are the others of a view.
		run_turnip(views_command(app.db_path, ['--add', form.get('type') or { '' }], [])) or {
			return plain_response('400 Bad Request', err.msg())
		}
		// A view is added as the last one.
		views := find_views(app.db_path) or { return plain_response('400 Bad Request', err.msg()) }

		return redirect(views.last().path())
	}

	// The others are /views/<id>/<action>.
	parts := path.split('/')
	if parts.len != 4 || parts[1] != 'views' {
		return plain_response('404 Not Found', 'not found')
	}
	id := parts[2]
	match parts[3] {
		'rename' {
			run_turnip(views_command(app.db_path, [id], [
				SetArg{'name', form.get('name') or { '' }},
			])) or { return plain_response('400 Bad Request', err.msg()) }
		}
		'main' {
			run_turnip(views_command(app.db_path, [id], [SetArg{'main', 'true'}])) or {
				return plain_response('400 Bad Request', err.msg())
			}
		}
		'duplicate' {
			run_turnip(views_command(app.db_path, ['--duplicate', id], [])) or {
				return plain_response('400 Bad Request', err.msg())
			}
			// The copy is the tab after it.
			views := find_views(app.db_path) or {
				return plain_response('400 Bad Request', err.msg())
			}
			for i, view in views {
				if view.id == id && i + 1 < views.len {
					return redirect(views[i + 1].path())
				}
			}
		}
		'remove' {
			run_turnip(views_command(app.db_path, ['--remove', id], [])) or {
				return plain_response('400 Bad Request', err.msg())
			}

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
// A mix that has the address of its tracklist goes straight there. Otherwise
// the search of the site is a form that is posted, so this is a page that posts
// it.
fn (mut app App) find_tracklist(tabs Tabs, id string, from string) Response {
	mix := find_mix(app.db_path, id) or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('No mix', err.msg())
		}
	}
	app.pending_mix = mix['id']
	app.pending_from = from
	if address := mix_tracklist_url(mix) {
		return redirect(address)
	}
	terms := search_terms(mix)

	return Response{
		body: tabs.shell('Find a tracklist', '', '', '<form class="search" id="search" method="post" action="${tracklists_search}" accept-charset="utf-8">
<input type="hidden" name="${tracklists_search_field}" value="${esc(terms)}">
<input type="hidden" name="${tracklists_search_selection}" value="${tracklists_search_tracklists}">
<p class="status">Searching 1001Tracklists for <b>${esc(terms)}</b>. Open the tracklist of the mix there, and then use the "Send to turnip" bookmark to go back to the mix.</p>
<button type="submit">Search</button>
</form>
<script>document.getElementById("search").submit();</script>')
	}
}

// import_page keeps the page of a tracklist that the bookmarklet sent as the
// page of the mix that was searched for (see keep_tracklist_page), as
// turnip import does, and shows the edit page of the mix with the fields that
// the settings set from it checked and filled in (see tracklist_page_sets).
// Nothing else is changed until that is saved.
fn (mut app App) import_page(tabs Tabs, page string) Response {
	read := parse_tracklist_page(page)
	if !is_tracklists_url(read.url) {
		return Response{
			status: '400 Bad Request'
			body:   tabs.message('Not a tracklist', 'This is not the page of a tracklist on ${tracklists_site}. Use the bookmark on the tracklist of the mix on 1001Tracklists.')
		}
	}
	// The mix that has the address of this tracklist is the one it's for,
	// whatever was searched for last. Only a tracklist that no mix has yet is
	// for the mix that was searched for.
	having := mixes_with_tracklist(app.db_path, read.url) or { []string{} }
	id := if having.len == 1 {
		having[0]
	} else if having.len > 1 {
		if app.pending_mix in having {
			app.pending_mix
		} else {
			return Response{
				status: '400 Bad Request'
				body:   tabs.message('Several mixes', 'The mixes ${having.join(', ')} all have the address of this tracklist, so it is not known which one it is for. Edit one of them and search 1001Tracklists from there first.')
			}
		}
	} else {
		app.pending_mix
	}
	if id == '' {
		return Response{
			status: '400 Bad Request'
			body:   tabs.message('No mix', 'There is no mix to send this to. Edit a mix and search 1001Tracklists from there first, and then send its tracklist.')
		}
	}
	from := if id == app.pending_mix { app.pending_from } else { '' }
	// What was searched for is used once, so an old search can't send a
	// tracklist to the wrong mix later.
	app.pending_mix = ''
	app.pending_from = ''

	sets := page_sets(app.db_path, id, page) or {
		return Response{
			status: '400 Bad Request'
			body:   tabs.message('Not imported', 'A setting of 1001Tracklists can not be used (see the settings): ${err.msg()}')
		}
	}
	mut enabled := map[string]string{}
	for set in sets {
		enabled[set.field] = set.value
	}
	// The page is kept as the mix's only when the edit page is saved (see
	// save_edit), so a page that isn't saved changes nothing.
	app.sent_pages[id] = page

	return app.edit_page(tabs, mixes_kind, EditTarget{ key: id }, from, enabled, '',
		sent_page: true
	)
}

// settings_page is the settings, which are changed by running "turnip
// settings" (see settings_command). entered is what was entered that couldn't
// be saved, by the names of the settings, with what went wrong.
fn (app App) settings_page(tabs Tabs, entered map[string]string, problem string) Response {
	saved := find_settings(app.db_path) or {
		return plain_response('500 Internal Server Error', err.msg())
	}
	shown := saved.map(Setting{it.name, entered[it.name] or { it.value }})
	mut rows := []string{}
	for i, field in tracklist_fields(shown) {
		name := tracklists_prefix + field.field
		before := tracklist_fields(saved)[i]
		label := field.field.replace('_', ' ').capitalize()
		rows << '<div class="field${if field.enabled { '' } else { ' off' }}">
<label><input type="checkbox" name="${esc(name + enabled_suffix)}" data-setting="${esc(name.replace('_',
			'-') + enabled_suffix.replace('_', '-'))}" data-initial="${before.enabled}"${if field.enabled {
			' checked'
		} else {
			''
		}}> ${esc(label)}</label>
<input type="text" name="${esc(name)}" value="${esc(field.template)}" data-setting="${esc(name.replace('_',
			'-'))}" data-initial="${esc(before.template)}" autocomplete="off">
</div>'
	}
	mut values := map[string]string{}
	mut initial := map[string]string{}
	for i, setting in shown {
		values[setting.name] = setting.value
		initial[setting.name] = saved[i].value
	}
	mut file_rows := []string{}
	for name, label in {
		root_dir_setting:  'Root directory'
		file_name_setting: 'File name'
	} {
		file_rows << '<div class="field"><label for="${name}">${label}</label><input type="text" id="${name}" name="${name}" value="${esc(values[name])}" data-setting="${name.replace('_', '-')}" data-initial="${esc(initial[name])}" autocomplete="off"></div>'
	}
	file_rows << '<div class="field"><label for="${move_globs_setting}">Also move</label><textarea id="${move_globs_setting}" name="${move_globs_setting}" rows="3" placeholder="One glob per line, such as *.jpg" data-setting="${move_globs_setting.replace('_', '-')}" data-initial="${esc(initial[move_globs_setting])}" autocomplete="off" spellcheck="false">${esc(values[move_globs_setting])}</textarea></div>'
	empty_checked := if values[remove_empty_dirs_setting] == 'true' { ' checked' } else { '' }
	file_rows << '<div class="field"><label><input type="checkbox" name="${remove_empty_dirs_setting}" data-setting="${remove_empty_dirs_setting.replace('_', '-')}" data-initial="${esc(initial[remove_empty_dirs_setting])}"${empty_checked}> Remove the folders that a move leaves empty</label></div>'
	cover_checked := if values[cover_file_setting] == 'true' { ' checked' } else { '' }
	cover_row := '<div class="field"><label><input type="checkbox" name="${cover_file_setting}" data-setting="${cover_file_setting.replace('_', '-')}" data-initial="${esc(initial[cover_file_setting])}"${cover_checked}> Write the cover art to ${cover_file_name} in the folder of each mix</label></div>'
	file_variables := file_name_variables().map('<code>\${${it}}</code>').join(', ')
	variables := tracklist_variables.map('<tr><td class="name"><code>\${${it.name}}</code></td><td>${esc(it.description)}</td><td class="example"><code>${esc(it.example)}</code></td></tr>').join('\n')
	base := shown_command(settings_command(app.db_path, []))
	status := if problem == '' { '' } else { '<pre class="problem">${esc(problem)}</pre>' }

	return Response{
		status: if problem == '' { '200 OK' } else { '400 Bad Request' }
		body:   tabs.shell('Settings', '', '', '<div class="edit settings">
<h2>Settings</h2>
<form id="settings" method="post" action="/settings">
<details class="command"><summary class="status">Saving runs this command, with the settings that were changed:</summary>
<pre class="command" id="command" data-base="${esc(base)}">${esc(base)}</pre>
</details>
${status}
<fieldset>
<legend>Files</legend>
<p class="status">Where <code>turnip organize</code> moves the files of the mixes to: into the root directory, each to the path that the file name makes from its fields, with the extension of the file. A directory that is empty for a mix (such as its grouping) is left out. Its cue sheet is moved with it. Nothing is moved until the root directory is set. The other files in the folder of a mix that a glob of Also move matches (such as <code>*.jpg</code>, or <code>*</code> for all of them) are moved with it into its new folder, but never the files of other mixes, a cue sheet (which is only moved with its own mix), or one where a file of the same name already is. From a folder that other mixes stay in, a mix only takes the files that are named as its file is, and the rest go with the last mix that leaves it. The folders that are left empty (or with only a .DS_Store) can be removed, up to the root directory.</p>
${file_rows.join('\n')}
${cover_row}
<p class="status">When it is checked, each folder that has a mix with cover art gets ${cover_file_name}, which is the cover art of its first mix (a JPEG as it is in the file, and anything else as a JPEG). A ${cover_file_name} that is there already is replaced when it is not that cover art. It is written after each sync, and after mixes are changed or moved.</p>
<details class="variables">
<summary>Fields that a file name can have</summary>
<p>${file_variables}, which are the fields of the mixes (see their Fields).</p>
</details>
<details class="variables">
<summary>Preview</summary>
<div id="preview" data-root-dir="${root_dir_setting}" data-file-name="${file_name_setting}">${file_name_preview(app.db_path, values[root_dir_setting],
			values[file_name_setting])}</div>
</details>
</fieldset>
<fieldset>
<legend>Labels</legend>
<p class="status">How the labels of the tracks are read, from cue sheets and tracklists (one per line). A label that is ignored is never a label of a track, whatever its case. What is in the square brackets of a track that the whole of a regular expression of comments matches (such as <code>#\\d+</code> for <code>[#12]</code>) is its comment instead, and a cue sheet that has one is written with it as the comment when it is read.</p>
<div class="field"><label for="${ignore_labels_setting}">Ignore</label><textarea id="${ignore_labels_setting}" name="${ignore_labels_setting}" rows="4" data-setting="${ignore_labels_setting.replace('_',
			'-')}" data-initial="${esc(initial[ignore_labels_setting])}" autocomplete="off" spellcheck="false">${esc(values[ignore_labels_setting])}</textarea></div>
<div class="field"><label for="${comment_labels_setting}">Comments</label><textarea id="${comment_labels_setting}" name="${comment_labels_setting}" rows="4" data-setting="${comment_labels_setting.replace('_',
			'-')}" data-initial="${esc(initial[comment_labels_setting])}" autocomplete="off" spellcheck="false">${esc(values[comment_labels_setting])}</textarea></div>
</fieldset>
<fieldset>
<legend>Default queries</legend>
<p class="status">The query that a new tab of each type has, which is a whole <code>SELECT</code> with its columns and its order. A query of a tab that is only an expression (such as <code>mix_loved</code>) is the condition of it, as is the value of an arrow (↗), which opens a new tab: <code>WHERE </code> becomes <code>WHERE</code> the expression <code>AND </code>, or the query gets a <code>WHERE</code> of its own when it has none. A <code>WHERE true</code> is replaced by the expression.</p>
${kinds.map(fn [values, initial] (kind Kind) string {
		name := default_query_setting(kind.name)
		return '<div class="field"><label for="${name}">${kind.name.capitalize()}</label><textarea id="${name}" name="${name}" rows="4" data-setting="${name.replace('_',
			'-')}" data-initial="${esc(initial[name])}" autocomplete="off" spellcheck="false">${esc(values[name])}</textarea></div>'
	}).join('\n')}
</fieldset>
<fieldset>
<legend>Genres</legend>
<p class="status">How the genres of a mix are written to its file when they are set, which the database always has all of. Save multiple genres writes each as a value of its own (or between commas in an ID3v2.3 tag, which can only have one). Comma and slash separated write them as one value, with <code>, </code> or <code> / </code> between them. Whatever this is, a sync splits the genre of a file at <code>, </code> and <code> / </code> (but not at a slash without spaces). Use first genre only writes the first, and Do not update leaves the genre of the file as it is: then the database keeps the genres that the file does not have, unless the genre of the file is changed by something else.</p>
<div class="field"><label for="${genre_tags_setting}">Write genres</label><select id="${genre_tags_setting}" name="${genre_tags_setting}" data-setting="${genre_tags_setting.replace('_',
			'-')}" data-initial="${esc(initial[genre_tags_setting])}">${genre_tags_options.map('<option value="${it.value}"${if values[genre_tags_setting] == it.value {
			' selected'
		} else {
			''
		}}>${esc(it.label)}</option>').join('')}</select></div>
</fieldset>
<fieldset>
<legend>1001Tracklists</legend>
<p class="status">The fields of a mix that are set from its tracklist on 1001Tracklists (see the edit page of a mix). A field that is checked is set to its value, where each variable is replaced by what the tracklist has, such as <code>\${import_date} \${import_title}</code>, and each <code>\${{ ... }}</code> is replaced by what an expression of SQL is, where each variable is a column, such as <code>\${import_title}\${{ COALESCE(&#39; @ &#39; || NULLIF(import_location, &#39;&#39;), &#39;&#39;) }}</code> for <code> @ </code> and the location only when there is one. The fields of the mix as it is now, such as <code>file_comment</code>, are columns too. It is not set if the tracklist has none of what its variables are. One that is not checked is not changed, and keeps its value for when it is checked again. It is only set when the edit page is saved.</p>
<div class="field head"><span class="label">Set</span><span class="to">To</span></div>
${rows.join('\n')}
<p class="status">A source that has an alias is the grouping of the name of the alias (<code>\${import_source}</code>), such as when a show is named for its artist on the site but not in the folders. One per line as <code>source = name</code>, where the source is a regular expression that the whole of the source has to match, whatever its case, such as <code>(Noisia&#39;s )?Vision Radio = Vision Radio</code>. The first that matches is the one.</p>
<div class="field"><label for="${source_aliases_setting}">Source aliases</label><textarea id="${source_aliases_setting}" name="${source_aliases_setting}" rows="4" placeholder="(Noisia&#39;s )?Vision Radio = Vision Radio" data-setting="${source_aliases_setting.replace('_',
			'-')}" data-initial="${esc(initial[source_aliases_setting])}" autocomplete="off" spellcheck="false">${esc(values[source_aliases_setting])}</textarea></div>
<details class="variables">
<summary>Variables of a tracklist</summary>
<table>
${variables}
</table>
</details>
</fieldset>
<div class="buttons">
<button type="submit" id="save">Save</button>
<button class="plain" type="button" onclick="history.back()">Cancel</button>
</div>
</form>
</div>
<script>${settings_js}</script>')
	}
}

// PreviewMix is a mix that the preview of the file names shows (see
// preview_mixes), which is what it has that makes a difference.
struct PreviewMix {
	about  string
	fields map[string]string
}

// preview_mixes are the mixes that the preview of the file names has, which
// aren't of the library: each shows where a mix goes when it has (or doesn't
// have) something.
const preview_mixes = [
	PreviewMix{'All of its fields', {
		'file_path':         '/Downloads/weekly-show-250.mp3'
		'file_grouping':     'Weekly Show'
		'file_artist':       'DJ Example'
		'file_album_artist': 'DJ Example'
		'file_title':        'Weekly Show 250'
		'title':             'Weekly Show 250: Guest Mix'
		'file_album':        'Weekly Show'
		'episode':           '250'
		'file_date':         '2024-05-17'
		'file_genre':        'Trance'
	}},
	PreviewMix{'No grouping', {
		'file_path':   '/Downloads/sunrise set.flac'
		'file_artist': 'The Example Duo'
		'file_title':  'Sunrise Set'
		'file_date':   '2023-08-02'
		'file_genre':  'Progressive House'
	}},
	PreviewMix{'No date', {
		'file_path':     '/Downloads/guest mix.m4a'
		'file_grouping': 'Guest Mixes'
		'file_artist':   'Somebody'
		'file_title':    'Guest Mix'
	}},
	PreviewMix{'A slash and a colon', {
		'file_path':     '/Downloads/live.mp3'
		'file_grouping': 'Live Sets'
		'file_artist':   'Artist A / Artist B'
		'file_title':    'Live: Main Stage'
		'file_date':     '2022-07-23'
	}},
	PreviewMix{'The second of two parts', {
		'file_path':         '/Downloads/weekly-show-200-part-2.mp3'
		'file_grouping':     'Weekly Show'
		'file_artist':       'DJ Example'
		'file_title':        'Weekly Show 200'
		'title':             'Weekly Show 200'
		'file_date':         '2020-01-09'
		'file_track_number': '2'
		'file_track_total':  '2'
	}},
	PreviewMix{'Only its file', {
		'file_path': '/Downloads/Untitled Mix.mp3'
	}},
]

// file_name_preview is where turnip organize would move the mixes of
// preview_mixes with a root directory and a file name, which don't have to be
// saved, as a table. Its expressions are run in the database (db_path). What is wrong with them is shown instead.
fn file_name_preview(db_path string, root_dir string, template string) string {
	dir := check_root_dir(root_dir) or { return '<p class="problem">${esc(err.msg())}</p>' }
	check_file_name(template) or { return '<p class="problem">${esc(err.msg())}</p>' }

	mut rows := []string{}
	for mix in preview_mixes {
		mut fields := mix.fields.clone()
		for name, value in expression_values(db_path, template, mix.fields) or {
			return '<p class="problem">${esc(err.msg())}</p>'
		} {
			fields[name] = value
		}
		to := organized_path(dir, template, fields)
		shown := if dir == '' { to.trim_left('/') } else { to.all_after(dir).trim_left('/') }
		mut has := []string{}
		for name in file_name_variables() {
			if value := mix.fields[name.all_after('mix_')] {
				has << '${name}: ${value}'
			}
		}
		has << 'file: ${os.file_name(mix.fields['file_path'] or { '' })}'
		rows << '<tr><td>${esc(mix.about)}</td><td>${esc(has.join(', '))}</td><td>${esc(shown)}</td></tr>'
	}
	root := if dir == '' {
		'The root directory is not set, so these are only the paths in it.'
	} else {
		'Into ${esc(dir)}.'
	}

	return '<p class="status">Where mixes such as these go (they are examples, not mixes of the library). ${root}</p>
<table class="preview">
<tr><th>When it has</th><th>Fields</th><th>Goes to</th></tr>
${rows.join('\n')}
</table>'
}

// settings_js keeps the command of the settings page as the settings that were
// changed, and a field that isn't checked faint (but it can still be changed).
// It quotes a value the same as shell_quote.
const settings_js = r'
(function () {
	var form = document.getElementById("settings");
	var command = document.getElementById("command");
	var quote = String.fromCharCode(39);
	function shellQuote(value) {
		if (/^[A-Za-z0-9_@%+=:,.\/-]+$/.test(value)) return value;
		if (value.indexOf(quote) >= 0 && !/["$`\\!]/.test(value)) return "\"" + value + "\"";
		return quote + value.split(quote).join(quote + "\\" + quote + quote) + quote;
	}
	function update() {
		var text = command.dataset.base;
		var any = false;
		form.querySelectorAll("[data-setting]").forEach(function (input) {
			var value = input.type === "checkbox" ? String(input.checked) : input.value;
			if (input.type === "checkbox") input.closest(".field").classList.toggle("off", !input.checked);
			if (value === input.dataset.initial) return;
			any = true;
			text += " -set-" + input.dataset.setting + "=" + shellQuote(value);
		});
		command.textContent = text;
		document.getElementById("save").disabled = !any;
	}
	// The preview of where the files go is of what is typed, a moment after
	// it was.
	var preview = document.getElementById("preview");
	var timer = null;
	var previewed = null;
	function showPreview() {
		var params = new URLSearchParams();
		[preview.dataset.rootDir, preview.dataset.fileName].forEach(function (name) {
			params.set(name, document.getElementById(name).value);
		});
		var address = "/settings/preview?" + params.toString();
		if (address === previewed) return;
		previewed = address;
		fetch(address).then(function (response) { return response.text(); }).then(function (html) {
			if (address === previewed) preview.innerHTML = html;
		});
	}
	form.addEventListener("input", function (event) {
		var id = event.target.id;
		if (id !== preview.dataset.rootDir && id !== preview.dataset.fileName) return;
		clearTimeout(timer);
		timer = setTimeout(showPreview, 250);
	});
	form.addEventListener("input", update);
	form.addEventListener("change", update);
	window.addEventListener("pageshow", update);
	update();
})();
'

// save_settings sets the settings that the settings page changed, by running
// the command that it showed.
fn (app App) save_settings(tabs Tabs, form urllib.Values) Response {
	saved := find_settings(app.db_path) or {
		return plain_response('500 Internal Server Error', err.msg())
	}
	mut entered := map[string]string{}
	mut sets := []SetArg{}
	for setting in saved {
		value := if is_bool_setting(setting.name) {
			// A checkbox that isn't checked isn't sent.
			if _ := form.get(setting.name) { 'true' } else { 'false' }
		} else {
			(form.get(setting.name) or { setting.value }).replace('\r\n', '\n')
		}
		entered[setting.name] = value
		if value != setting.value {
			sets << SetArg{setting.name, value}
		}
	}
	if sets.len > 0 {
		run_turnip(settings_command(app.db_path, sets)) or {
			return app.settings_page(tabs, entered, err.msg())
		}
	}

	return redirect('/settings')
}

// edit_page is the form that sets fields of the one of a kind that has a key.
// It's made from the fields table: which fields can be set, the element of the
// form for each (by its type) and which of them are of the audio files. enabled
// is the fields that are being set with their values, and problem is what went
// wrong with saving them.
// EditPageOptions is how an edit page is shown. organize_off is that moving the
// files was unchecked (as it's checked at first).
@[params]
struct EditPageOptions {
	organize_off bool
	// sent_page is for the edit page that the page of a tracklist filled in,
	// which keeps that page when it's saved (see App.sent_pages).
	sent_page bool
}

fn (app App) edit_page(tabs Tabs, kind Kind, target EditTarget, from string, enabled map[string]string, problem string, options EditPageOptions) Response {
	rows_of := find_rows(app.db_path, kind, target) or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('Nothing to edit', err.msg())
		}
	}
	row := rows_of[0]
	bulk := target.is_bulk()
	registry := find_fields(app.db_path, kind)

	// The fields in their order, whatever their groups are. A field that can be
	// set is an element of the form, and one that can't is what it is, for
	// reference. The tracklist is beside the other fields, and what can't be
	// set is under them.
	mut rows := []string{}
	mut tracks := ''
	mut details := []string{}
	for group in field_groups(registry).map(form_order(it)) {
		for field in group {
			name := field.column_name
			// What they all have, or none if they differ.
			common := common_value(rows_of, field)
			if !field.is_edited() {
				// Not what there is none of, or what is only an image, or
				// what they don't all have.
				same := common or { '' }
				if same == '' || field.type_name == 'cover' {
					continue
				}
				shown := if name == 'mix_page_cache' {
					format_size(same.len)
				} else {
					kind.shown(name, Cell{ text: same })
				}
				details << '<div class="field"><span class="label" title="${esc(field.description)}">${esc(field.label())}</span><span class="value">${esc(shown)}</span></div>'
				continue
			}
			// What is enabled is by the name that sets it.
			short := field.short_name()
			checked := short in enabled
			current := if field.type_name == 'duration' {
				// The seconds are written as they're shown, which can be set.
				if text := common { kind.shown(name, Cell{ text: text }) } else { '' }
			} else {
				common or { '' }
			}
			// A cover is set to an image, not to the ID that it has.
			value := if checked {
				enabled[short]
			} else if field.type_name == 'cover' {
				''
			} else {
				current
			}
			// What it has now, which stays as it is while the field is edited.
			now := if _ := common {
				if current == '' {
					'<i>empty</i>'
				} else if field.type_name == 'cover' {
					'<img src="/covers/${esc(current)}" alt="" class="cover">'
				} else if field.type_name in ['urls', 'labels', 'genres'] {
					// One per line, as they're edited.
					current.split_into_lines().map(esc(it)).join('<br>')
				} else {
					esc(current)
				}
			} else {
				'<i>${count_values(rows_of, field)} different</i>'
			}
			tag := if field.id3_tag == '' { '' } else { ' (${field.id3_tag})' }
			// What a value is compared to, to show that it changes it. Without
			// one (when they differ), any value changes it.
			data_now := if _ := common { ' data-now="${esc(current)}"' } else { '' }
			label := '<label title="${esc(field.description + tag + set_effect(kind, field))}"><input type="checkbox" name="set-${esc(short)}" data-field="${esc(short)}"${data_now}${if checked {
				' checked'
			} else {
				''
			}}> ${esc(form_label(field, registry))}${tag_mark(kind, field)}</label>'
			input := edit_input(field, value)
			if short == 'tracklist' {
				loved := if common != none {
					loved_tracks(app.db_path, row['file_path'] or { '' }).keys().map(it.str()).join(',')
				} else {
					''
				}
				differ := if common == none { '<span class="now">${now}</span>' } else { '' }
				tracks = '<fieldset aria-label="Tracklist">
<div class="field tracklist" data-loved="${loved}">
<div class="title">${label}${differ}<span class="hint">[time] number. Artist - Title (Version) [Label] {Comment}</span>
<details class="menu info"><summary title="How to write a tracklist" aria-label="How to write a tracklist">ⓘ</summary><div><p>One track per line, as <code>[H:MM:SS] 1. Artist - Title (Version) [Label] {Comment}</code>, where the version, the label and the comment are each left out without one. The time is left out where it is not known, and it is then estimated. An estimated time is written <code>[~H:MM:SS]</code>, and is estimated again when it is saved, so replace the <code>~</code> with a space for a time that is known. When any are estimated, the others are <code>[ H:MM:SS]</code> to line up. The numbers are only to read it: the tracks are numbered from 1 in their order. Each track is compared to the one that it is now, wherever it is, with what differs highlighted (but not its number), and the changes are listed under it. An empty line is nothing. A <code> - </code> in a name is written <code> \\- </code>, and a <code>\\</code> makes the character after it only that character. Setting it writes the cue sheet of the mix (a new one next to the file without one) and replaces its tracks.</p></div></details></div>
${input}
<div class="changes" id="changes" hidden>
<div class="title"><span class="about"></span><label title="Also the tracks that are the same, to see if the tracks are lined up"><input type="checkbox" id="all-lines"> Show all lines</label></div>
<div class="list"></div>
</div>
</div>
</fieldset>'
				continue
			}
			if field.type_name == 'cover' {
				// What it is now, and the one that it would be set to beside it
				// (see edit_js). What sets it, and which is which, are only
				// shown while it's checked, but have their space the whole
				// time so that nothing moves.
				current_cover := if common != none && current == '' {
					'<span class="none">No cover</span>'
				} else {
					now
				}
				rows << '<div class="field cover-field">
${label}
<div class="to">
<div class="covers">
<figure><div class="art">${current_cover}</div><figcaption>Current cover</figcaption></figure>
<figure class="cover-new"><div class="art"><img alt="" class="cover" hidden><span class="none">Without an image, saving removes the cover</span><span class="problem" hidden>It is not an image that can be read.</span></div><figcaption>New cover</figcaption></figure>
</div>
${input}
</div>
</div>'
				continue
			}
			// What it is now is shown by an icon beside it while it's changed to
			// something else (see edit_js), which has its space the whole time
			// so that nothing moves. Values that differ are always shown under
			// it, as the element doesn't have them.
			always := common == none
			was := if always {
				'<span class="now" title="The value now">${now}</span>'
			} else {
				'<span class="was" tabindex="0" aria-label="The value now">${was_icon}<span class="now">was: ${now}</span></span>'
			}
			html_row := '<div class="field">
${label}
<div${class_html('to', entity_class(field.column_name))}>${input}${was}</div>
</div>'
			// A number and its total are on one line, as "Track 3 / 12".
			number := short.replace('_total', '_number')
			if short.ends_with('_total') && rows.len > 0
				&& rows.last().contains('data-field="${number}"') {
				rows[rows.len - 1] = '<div class="pair">
${rows.last()}
<span class="slash">/</span>
${html_row}
</div>'
			} else {
				rows << html_row
			}
		}
	}
	mut form_html := '<fieldset aria-label="Fields">
${rows.join('\n')}
</fieldset>'
	if details.len > 0 {
		form_html += '
<details class="details"><summary title="What can not be changed here">Details</summary>
<fieldset aria-label="Details">
${details.join('\n')}
</fieldset>
</details>'
	}
	status := if problem == '' { '' } else { '<pre class="problem">${esc(problem)}</pre>' }
	base := shown_command(edit_command(app.db_path, kind, target, []))
	name := if bulk {
		'${rows_of.len} ${if rows_of.len == 1 { kind.one } else { kind.name }}'
	} else if kind.field_kind(kind.key) == .id {
		'<span class="of-artist">${shown_html_name(row[named_column(kind, 'artist')] or { row['track_artist'] })}</span> – ${esc(row[named_column(kind, 'title')] or {
			row['track_title']
		})}'
	} else {
		'<span${class_html(entity_class(kind.key))}>${esc(target.key)}</span>'
	}
	about := if bulk {
		'Saving runs this command, which sets the fields that are checked of each of what the query lists, one at a time. It stops at the first that fails, and the ones before it stay changed:'
	} else {
		'Saving runs this command:'
	}
	// A query that has no condition is all of them, which is easy to not mean.
	everything := if bulk && is_everything(target.query) {
		'<p class="problem warning">This will update all ${rows_of.len} ${kind.name}, as the query has no <code>WHERE</code>.</p>'
	} else {
		''
	}
	tracklists := if kind.name == 'mixes' && !bulk && tabs.address != '' {
		tracklists_section(tabs, short_row(mixes_kind, row), from)
	} else {
		''
	}
	organize_html := if kind.writes_files() {
		organize_section(app.db_path, kind, !options.organize_off, if kind.name == 'mixes' && !bulk {
			path_section(app.db_path, target.key, enabled)
		} else {
			''
		})
	} else {
		''
	}
	what := if bulk && rows_of.len > 1 {
		'these ${rows_of.len} ${kind.name}'
	} else {
		'this ${kind.one}'
	}
	// Removing is a button of its own, which asks first (see edit_js), and is
	// instead of saving anything.
	remove_button := '<button type="submit" class="danger remove" name="remove" value="1" id="remove" data-what="${esc(what)}" title="${esc(remove_descriptions[kind.name] or {
		''
	})} Nothing else is changed, and nothing is removed if any of it can not be.">Remove ${of_count(kind, if bulk {
		rows_of.len
	} else {
		1
	})}…</button>'
	hidden := if bulk {
		'<input type="hidden" name="q" value="${esc(target.query)}">'
	} else if options.sent_page {
		'<input type="hidden" name="key" value="${esc(target.key)}"><input type="hidden" name="keep-page" value="1">'
	} else {
		'<input type="hidden" name="key" value="${esc(target.key)}">'
	}

	return Response{
		status: if problem == '' { '200 OK' } else { '400 Bad Request' }
		body:   tabs.shell(if bulk { 'Bulk edit ${kind.name}' } else { 'Edit a ${kind.one}' }, '', '', '<div class="edit editing">
<div class="top">
<h2>${name}</h2>
<button type="button" class="plain" id="show-command" aria-expanded="false" aria-controls="command-section" title="Show the command that saving runs">Show command</button>
${tracklists}
</div>
<div class="command" id="command-section" hidden>
<p class="status">${about}</p>
<pre class="command" id="command" data-base="${esc(base)}">${esc(base)}</pre>
</div>
${everything}
${status}
<form id="edit" method="post" action="/edit/${kind.name}">
${hidden}
<input type="hidden" name="from" value="${esc(from)}">
<div class="panes${if tracks == '' { '' } else { ' split' }}">
<div class="fields">
${form_html}
</div>
${tracks}
</div>
<div class="bar">
${organize_html}
<div class="buttons">
<span class="status" id="count"></span>
<button type="submit" id="save">Save</button>
<button class="plain" type="button" onclick="history.back()">Cancel</button>
${remove_button}
</div>
</div>
</form>
</div>
<script>${tracklist_js}${edit_js}</script>')
	}
}

// was_icon is a clock, for the value that a field had before it was changed.
const was_icon = '<svg viewBox="0 0 16 16" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" aria-hidden="true"><circle cx="8" cy="8" r="6.2"/><path d="M8 4.5V8l2.4 1.6"/></svg>'

// form_label is the label of a field on the edit page. A number that is on a
// line with its total (such as file_track_number) is only what it's of, and the
// total has none. A field of a mix that its file also has (such as mix_title)
// says that it's of the mix, as they are both in the form.
fn form_label(field FieldRow, registry []FieldRow) string {
	label := field.label()
	if label.ends_with(' number') {
		return label.all_before_last(' number')
	}
	if label.ends_with(' total') {
		return ''
	}
	if registry.any(it.is_edited() && it.column_name != field.column_name
		&& it.column_name == file_prefix + field.short_name())
	{
		return 'Mix ${label.to_lower()}'
	}

	return label
}

// tag_mark is after the label of a field that is a tag of the audio file (or of
// the files of its mixes), as setting it changes the file. A total is on the
// line of its number, which has it.
fn tag_mark(kind Kind, field FieldRow) string {
	if field.id3_tag == '' || field.short_name().ends_with('_total') {
		return ''
	}
	about := if kind.name == 'mixes' {
		'The ${field.id3_tag} tag of the audio file, which is changed by setting this'
	} else {
		'The ${field.id3_tag} tag of the audio files of its mixes, which are changed by setting this'
	}

	return ' <span class="tag" title="${esc(about)}">♪</span>'
}

// set_effect is what setting a field changes other than the database, to end
// its description on the edit page.
fn set_effect(kind Kind, field FieldRow) string {
	mix := kind.name == 'mixes'

	return if field.short_name() in kind.cue_fields() {
		if mix {
			' Setting it writes the cue sheet of the mix, if it has one.'
		} else {
			' Setting it writes the cue sheet of each mix that has the track.'
		}
	} else if field.id3_tag != '' {
		if mix {
			' Setting it changes the file.'
		} else {
			' Setting it changes the files of its mixes.'
		}
	} else if mix {
		// The description says so.
		''
	} else {
		' Setting it does not change any file.'
	}
}

// organize_address is where the mixes that a query lists are organized (see
// organize_page). from is the page to go back to.
fn organize_address(query string, from string) string {
	return '/organize?q=${urllib.query_escape(where_condition(query))}&from=${urllib.query_escape(from)}'
}

// organize_command is turnip organize of the mixes that a query lists.
fn organize_command(db_path string, query string) []string {
	mut args := ['organize']
	if db_path != default_db_path {
		args << ['--db', db_path]
	}
	args << query

	return args
}

// organize_page is where the mixes that a query lists would be moved to (as
// turnip organize --dry-run shows), and a button that moves them by running
// turnip organize. Nothing is moved until then. problem is what went wrong
// when they were moved.
fn (app App) organize_page(tabs Tabs, query string, from string, problem string) Response {
	plan := plan_organize(app.db_path, query) or {
		return Response{
			status: '400 Bad Request'
			body:   tabs.shell('Organize mixes', '', '', '<div class="edit">
<h2>Organize mixes</h2>
<pre class="problem">${esc(err.msg())}</pre>
<p class="status">Where the files go is from the root directory and the file name in the <a href="/settings">settings</a>.</p>
<div class="buttons"><button class="plain" type="button" onclick="history.back()">Back</button></div>
</div>')
		}
	}
	command := shown_command(organize_command(app.db_path, query))
	status := if problem == '' { '' } else { '<pre class="problem">${esc(problem)}</pre>' }
	mut rows := []string{}
	for move in plan.moves {
		cue := if move.cue_to == '' { '' } else { ' (with its cue sheet)' }
		mut also := move.others.map('<br>+ ${esc(os.file_name(it.from))}').join('')
		also += move.left.map('<br>! ${esc(it)}').join('')
		rows << '<tr><td>${esc(move.from)}${cue}${also}</td><td>${esc(move.to.all_after(plan.organizer.root_dir).trim_left('/'))}</td></tr>'
	}
	for line in plan.skipped {
		rows << '<tr><td>${esc(line.all_before(': '))}</td><td class="problem">${esc(line.all_after(': '))}</td></tr>'
	}
	of := '${plan.total} ${if plan.total == 1 { 'mix' } else { 'mixes' }}'
	summary := '${plan.moves.len} of ${of} to move into ${esc(plan.organizer.root_dir)}, ${plan.unchanged} already there${if plan.skipped.len > 0 {
		', ${plan.skipped.len} can not be moved'
	} else {
		''
	}}.'
	table := if rows.len == 0 {
		''
	} else {
		'<table class="preview">
<tr><th>File</th><th>Goes to</th></tr>
${rows.join('\n')}
</table>'
	}
	button := if plan.moves.len == 0 {
		''
	} else {
		'<button type="submit" id="save">Organize</button>'
	}

	return Response{
		status: if problem == '' { '200 OK' } else { '400 Bad Request' }
		body:   tabs.shell('Organize mixes', '', '', '<div class="edit">
<h2>Organize ${of}</h2>
<p class="status">Organizing runs this command, which moves each file (with its cue sheet) to where the root directory and the file name in the <a href="/settings">settings</a> say, and writes its cue sheet again:</p>
<pre class="command">${esc(command)}</pre>
${status}
<p class="status">${summary}</p>
${table}
<form method="post" action="/organize" id="organize-form">
<input type="hidden" name="q" value="${esc(query)}">
<input type="hidden" name="from" value="${esc(from)}">
<div class="buttons">
${button}
<button class="plain" type="button" onclick="history.back()">Cancel</button>
</div>
</form>
</div>
<script>${once_js}</script>')
	}
}

// stream_organize is the page of organize_page while the mixes are moved, as
// stream_save is of an edit page. Then it goes back to the view, or it's the
// page again with what went wrong.
fn (app App) stream_organize(mut conn net.TcpConn, tabs Tabs, query string, from string, command []string) {
	conn.write_string(tabs.shell('Organizing', '', '', progress_html.replace('Saving…',
		'Organizing…')) + progress_js) or { return }
	output := stream_command(command, fn [mut conn] (line ProgressLine) {
		conn.write_string('<script>progress(${line.done}, ${line.total}, ${js_string(line.text())})</script>\n') or {}
	}) or {
		page := app.organize_page(tabs, query, from, err.msg()).body
		conn.write_string('<script>addEventListener("load", function () { document.open(); document.write(${js_string(page)}); document.close(); });</script>\n') or {}
		return
	}
	// A move that failed doesn't fail the command, so it's shown.
	failed := output.split_into_lines().filter(it.starts_with('failed '))
	if failed.len > 0 {
		page := app.organize_page(tabs, query, from, failed.join('\n')).body
		conn.write_string('<script>addEventListener("load", function () { document.open(); document.write(${js_string(page)}); document.close(); });</script>\n') or {}
		return
	}
	conn.write_string('<script>location.replace(${js_string(if from.starts_with('/views/') {
		from
	} else {
		'/'
	})})</script>\n') or {}
}

// shown_html_name is the name of an artist, or "ID" in italics without one.
fn shown_html_name(name string) string {
	return if name == '' { unknown_html } else { esc(name) }
}

// organize_section is the part of an edit page that moves the files after they
// are written, as turnip organize does. It can't be checked without a root
// directory. paths is where the file of a mix is and goes (see path_section).
fn organize_section(db_path string, kind Kind, checked bool, paths string) string {
	files := if kind.name == 'mixes' { 'file' } else { 'files of its mixes' }
	if _ := new_organizer(db_path) {
		return '<fieldset class="organize">
<legend>Organize</legend>
<label><input type="checkbox" name="organize" id="organize"${if checked {
			' checked'
		} else {
			''
		}}> Move the ${files} to where ${if kind.name == 'mixes' { 'it goes' } else { 'they go' }} in the root directory after saving</label>
<details class="help"><summary title="About organizing" aria-label="About organizing">ⓘ</summary><p class="status">Where each goes is from the root directory and the file name in the <a href="/settings">settings</a>, as <code>turnip organize</code> does, with the cue sheet. Saving fails if a file can not be moved, after it was changed.</p></details>
${paths}
</fieldset>'
	}

	return '<fieldset class="organize">
<legend>Organize</legend>
<label><input type="checkbox" name="organize" id="organize" disabled> Move the ${files} to where ${if kind.name == 'mixes' { 'it goes' } else { 'they go' }} in the root directory after saving</label>
<p class="status">The root directory is not set, so the files can not be moved. Set it in the <a href="/settings">settings</a>.</p>
</fieldset>'
}

// path_section is where the file of a mix is now and where organize would move
// it to, one under the other in a fixed width font so that they can be
// compared. The new one is yellow when it isn't where the file is. It's of the
// fields that start checked (enabled), and the page asks for it again as the
// fields change (see edit_js). Without a root directory there is nothing to
// move it to.
fn path_section(db_path string, id string, enabled map[string]string) string {
	from, to := mix_paths(db_path, id, enabled) or { return '' }

	return '<pre class="paths${if to != from { ' differs' } else { '' }}" id="paths" data-key="${esc(id)}" data-from="${esc(from)}">Now: ${esc(from)}
New: <span id="new-path">${path_diff_html(from, to)}</span></pre>'
}

// path_diff_html is a path with each character that isn't the one at the same
// place of another path (by characters, not bytes) highlighted, as are those
// after the end of it. edit_js does the same as the path changes.
fn path_diff_html(from string, to string) string {
	before := from.runes()
	mut shown := ''
	mut run := ''
	mut differs := false
	for i, c in to.runes() {
		d := i >= before.len || before[i] != c
		if d != differs && run != '' {
			shown += if differs { '<span class="diff">${esc(run)}</span>' } else { esc(run) }
			run = ''
		}
		differs = d
		run += c.str()
	}
	if run != '' {
		shown += if differs { '<span class="diff">${esc(run)}</span>' } else { esc(run) }
	}

	return shown
}

// tracklists_section is beside the title of the edit page of a mix: a button
// that goes to its tracklist on 1001Tracklists (or searches for it), which
// turnip can't read itself, and how to set up what sends it back.
fn tracklists_section(tabs Tabs, mix map[string]string, from string) string {
	find := '/mixes/${mix['id']}/find' + if from == '' {
		''
	} else {
		'?from=${urllib.query_escape(from)}'
	}
	label, about := if address := mix_tracklist_url(mix) {
		'Open in 1001tracklists', address
	} else {
		'Search in 1001tracklists', 'Search for ${search_terms(mix)}'
	}

	return '<div class="tracklists">
<details class="menu info"><summary title="How to set this up" aria-label="How to set this up">ⓘ</summary>
<div>
<p>The fields of a mix can be filled in from its tracklist on 1001Tracklists. The site only answers a browser, so a bookmark sends the page of the tracklist back here.</p>
<p><b>First time setup</b></p>
<p>Drag <a class="bookmarklet" href="${esc(tabs.bookmarklet())}" title="Drag this to the bookmarks bar" onclick="alert(&#34;Drag this to the bookmarks bar.&#34;); return false">Send to turnip</a> to the bookmarks bar. This is only needed once (and again if the app is started at another address). Which fields are filled in is in the <a href="/settings">settings</a>.</p>
<p><b>For each mix</b></p>
<ol>
<li>Click <b>${label}</b>, and open the tracklist of the mix there if it was a search. Do this first: it leaves this page, so anything changed here that is not saved is lost.</li>
<li>On the tracklist, click the <b>Send to turnip</b> bookmark. It comes back here with the fields checked and filled in, to check and save.</li>
</ol>
</div>
</details>
<a class="button plain" href="${esc(find)}" title="${esc(about)}. Anything changed here that is not saved is lost.">${label}</a>
</div>'
}

// once_js only sends the organize form once (such as with a double click),
// until it's gone back to, as edit_js does for the edit page.
const once_js = '(function () { var form = document.getElementById("organize-form"); var save = document.getElementById("save"); var sent = false; form.addEventListener("submit", function (event) { if (sent) { event.preventDefault(); return; } sent = true; setTimeout(function () { if (save) save.disabled = true; }); }); window.addEventListener("pageshow", function () { sent = false; if (save) save.disabled = false; }); })();'

// tracklist_js reads the text of a tracklist as parse_track_line does, and
// finds which of its tracks are the same ones as in another. It doesn't use the
// page, so that it can be tested without one.
const tracklist_js = r'
// trackParts is the time of a line of a tracklist (with the spaces after it),
// its number and the rest.
function trackParts(line) {
	var parts = /^(\s*(?:\[\s*~?\s*[0-9:]+\s*\]\s*)?)([0-9]+\.\s*)?([\s\S]*)$/.exec(line);
	return [parts[1], parts[2] || "", parts[3]];
}
// trackKey is what a line is when it is saved: without its number (as the
// tracks are numbered in their order), the spaces around its parts or a zero in
// front of the hours.
function trackKey(line) {
	var parts = trackParts(line);
	return parts[0].replace(/\s/g, "").replace(/^(\[~?)0+(?=[0-9]+:[0-9]+:)/, "$1") + " " + parts[2].trim();
}
// trackLines is what a tracklist is when it is saved, where an empty line is
// nothing.
function trackLines(text) {
	return text.split("\n").filter(function (line) { return line.trim() !== ""; }).map(trackKey).join("\n");
}
// trackSpans is the whole of a line in parts of what each is: time (or
// estimated, if it is one), number, artist, version, label, comment, unknown (an
// "ID" as the artist, the title or at the start of the version), or "" for the
// rest. A line that can not be read is all of it invalid.
function trackSpans(text) {
	if (text.trim() === "") return [["", text]];
	var invalid = [["invalid", text]];
	// A tab is a space.
	var line = text.replace(/\t/g, " ");
	var parts = trackParts(line);
	var from = parts[0].length + parts[1].length;
	var time = parts[0].trimEnd();
	var estimated = time.indexOf("~") >= 0;
	if (time !== "" && !/^[0-9]+(:[0-5][0-9]){1,2}$/.test(time.replace(/[\[\]~\s]/g, ""))) return invalid;
	// A backslash makes the character after it only a character.
	var escaped = [];
	for (var e = from; e < line.length; e++) {
		if (line[e] === "\\" && e + 1 < line.length) {
			escaped[e] = escaped[e + 1] = true;
			e++;
		}
	}
	function is(i, c) { return line[i] === c && !escaped[i]; }
	var dash = -1;
	for (var i = from; i < line.length - 2 && dash < 0; i++) {
		if (is(i, " ") && is(i + 1, "-") && is(i + 2, " ")) dash = i;
	}
	if (dash < 0 || line.slice(from, dash).trim() === "" || line.slice(dash + 3).trim() === "") return invalid;
	var titleAt = dash + 3;
	while (is(titleAt, " ")) titleAt++;
	var end = line.length;
	var found = [];
	function trimEnd() { while (end > titleAt && is(end - 1, " ")) end--; }
	// take finds the brackets at the end, which is false if they have no pair.
	function take(open, close, name) {
		var depth = 0;
		for (var i = end - 1; i >= titleAt; i--) {
			if (is(i, close)) depth++;
			else if (is(i, open) && --depth === 0) {
				// Only brackets is a title.
				if (line.slice(titleAt, i).trim() === "") return true;
				found.unshift([i, end, name]);
				end = i;
				trimEnd();
				return true;
			}
		}
		return false;
	}
	trimEnd();
	var label = false;
	var comment = false;
	while (true) {
		if (!comment && is(end - 1, "}")) {
			if (!take("{", "}", "comment")) return invalid;
			comment = true;
		} else if (!label && is(end - 1, "]")) {
			if (!take("[", "]", "label")) return invalid;
			label = true;
		} else break;
	}
	if (is(end - 1, ")") && !take("(", ")", "version")) return invalid;
	function isID(from, to) { return line.slice(from, to).trim().toLowerCase() === "id"; }
	if (isID(titleAt, end)) found.unshift([titleAt, end, "unknown"]);
	found.unshift(
		[0, time.length, estimated ? "estimated" : "time"],
		[parts[0].length, parts[0].length + parts[1].trimEnd().length, "number"],
		[from, dash, isID(from, dash) ? "unknown" : "artist"]
	);
	found = found.flatMap(function (part) {
		var id = part[2] === "version" && /^(\(\s*)id(?=\s*\)$| )/i.exec(line.slice(part[0], part[1]));
		if (!id) return [part];
		var at = part[0] + id[1].length;
		return [[part[0], at, "version"], [at, at + 2, "unknown"], [at + 2, part[1], "version"]];
	});
	var spans = [];
	var at = 0;
	found.forEach(function (part) {
		if (part[0] > at) spans.push(["", text.slice(at, part[0])]);
		if (part[1] > part[0]) spans.push([part[2], text.slice(part[0], part[1])]);
		at = part[1];
	});
	if (at < text.length) spans.push(["", text.slice(at)]);
	return spans;
}
// longest is the pairs (of indexes) of two lists that are in the same order in
// both and have the highest total score, where a pair that scores 0 is not one.
function longest(a, b, score) {
	var best = [];
	for (var i = 0; i <= a.length; i++) {
		best.push(new Array(b.length + 1).fill(0));
		for (var j = 1; i > 0 && j <= b.length; j++) {
			var s = score(a[i - 1], b[j - 1]);
			best[i][j] = Math.max(best[i - 1][j], best[i][j - 1], s > 0 ? best[i - 1][j - 1] + s : 0);
		}
	}
	var pairs = [];
	i = a.length;
	j = b.length;
	while (i > 0 && j > 0) {
		if (best[i][j] === best[i - 1][j]) i--;
		else if (best[i][j] === best[i][j - 1]) j--;
		else pairs.unshift([--i, --j]);
	}
	return pairs;
}
// textMarks is where each of two texts has what the other does not, by words.
function textMarks(was, now) {
	function words(text) { return text.match(/[\p{L}\p{N}]+|[^\p{L}\p{N}]/gu) || []; }
	var a = words(was);
	var b = words(now);
	var pairs = longest(a, b, function (x, y) { return x === y ? (/[\p{L}\p{N}]/u.test(x) ? 4 : 1) : 0; });
	function marks(list, side) {
		var same = new Set(pairs.map(function (pair) { return pair[side]; }));
		var found = [];
		var at = 0;
		list.forEach(function (word, i) {
			var last = found[found.length - 1];
			if (!same.has(i)) {
				if (last && last[1] === at) last[1] = at + word.length;
				else found.push([at, at + word.length]);
			}
			at += word.length;
		});
		return found;
	}
	return [marks(a, 0), marks(b, 1)];
}
// lineMarks is where each of two lines of tracks differs, but for the numbers.
function lineMarks(was, now) {
	var a = trackParts(was);
	var b = trackParts(now);
	var rest = textMarks(a[2].trimEnd(), b[2].trimEnd());
	function moved(marks, parts) {
		var by = parts[0].length + parts[1].length;
		return marks.map(function (mark) { return [mark[0] + by, mark[1] + by]; });
	}
	function time(parts) {
		var text = parts[0].trimEnd();
		return text === "" || a[0].replace(/\s/g, "") === b[0].replace(/\s/g, "") ? [] : [[0, text.length]];
	}
	return [time(a).concat(moved(rest[0], a)), time(b).concat(moved(rest[1], b))];
}
// pairTracks is every track of a tracklist as it was and as it is now, in their
// order. A track is the same one if it has the same name, or else about the
// same name or the same time, or it takes the place of the ones that are gone.
function pairTracks(was, now) {
	function tracks(text) {
		var number = 0;
		return text.split("\n").map(function (line, i) {
			if (line.trim() === "") return null;
			var parts = trackParts(line);
			var time = parts[0].replace(/[^0-9:]/g, "");
			return {
				text: line, line: i, number: ++number, key: trackKey(line), rest: parts[2].trim(),
				words: new Set(parts[2].toLowerCase().match(/[\p{L}\p{N}]+/gu) || []),
				time: time === "" ? null : time.split(":").reduce(function (sum, part) { return sum * 60 + Number(part); }, 0)
			};
		}).filter(Boolean);
	}
	function score(a, b) {
		if (a.key === b.key) return 4;
		if (a.rest === b.rest) return 3;
		var both = 0;
		a.words.forEach(function (word) { if (b.words.has(word)) both++; });
		var alike = a.words.size + b.words.size === 0 ? 0 : 2 * both / (a.words.size + b.words.size);
		if (alike >= 0.5) return 1 + alike;
		return a.time !== null && b.time !== null && Math.abs(a.time - b.time) <= 30 ? 0.5 + alike : 0;
	}
	var a = tracks(was);
	var b = tracks(now);
	var found = [];
	function add(x, y) {
		if (!x || !y) {
			found.push({ kind: x ? "removed" : "added", was: x, now: y, same: false, wasMarks: [], nowMarks: y ? [[0, y.text.length]] : [] });
			return;
		}
		var marks = x.key === y.key ? [[], []] : lineMarks(x.text, y.text);
		found.push({ kind: x.key === y.key ? "same" : "changed", was: x, now: y, same: x.rest === y.rest, wasMarks: marks[0], nowMarks: marks[1] });
	}
	var i = 0;
	var j = 0;
	longest(a, b, score).concat([[a.length, b.length]]).forEach(function (pair) {
		var together = pair[0] - i === pair[1] - j;
		while (i < pair[0]) add(a[i++], together ? b[j++] : null);
		while (j < pair[1]) add(null, b[j++]);
		if (i < a.length && j < b.length) add(a[i++], b[j++]);
	});
	return found;
}
'

// edit_js keeps the edit page as its checkboxes are: changing a field checks it,
// unchecking it puts back what it is now, the command has the fields that are
// checked, and there is nothing to save without any. It quotes a value the same as
// shell_quote.
const edit_js = r'
(function () {
	var form = document.getElementById("edit");
	var command = document.getElementById("command");
	var quote = String.fromCharCode(39);
	function shellQuote(value) {
		if (/^[A-Za-z0-9_@%+=:,.\/-]+$/.test(value)) return value;
		if (value.indexOf(quote) >= 0 && !/["$`\\!]/.test(value)) return "\"" + value + "\"";
		return quote + value.split(quote).join(quote + "\\" + quote + quote) + quote;
	}
	// The command is only shown, under the title, once it is asked for.
	var showCommand = document.getElementById("show-command");
	showCommand.addEventListener("click", function () {
		var section = document.getElementById("command-section");
		section.hidden = !section.hidden;
		showCommand.setAttribute("aria-expanded", String(!section.hidden));
		showCommand.textContent = section.hidden ? "Show command" : "Hide command";
	});
	// Removing is a button of its own, which asks first.
	var remove = document.getElementById("remove");
	var save = document.getElementById("save");
	// changes is if the value of a field is not what it is now. A heart that
	// is not set is false, and the lines of a box are compared without the
	// carriage returns that a browser can add.
	function changes(box, input) {
		if (box.dataset.now === undefined) return true;
		var now = box.dataset.now.replace(/\r/g, "");
		var value = input.value.replace(/\r/g, "");
		// An empty line of a tracklist is nothing, nor is the number of a
		// track (see showLines).
		if (box.dataset.field === "tracklist") {
			now = trackLines(now);
			value = trackLines(value);
		}
		if (input.tagName === "SELECT" && now === "") now = "false";
		return value !== now;
	}
	// original is the value of a field that is not changed. A cover has none, as
	// it is set to an image and not to the ID that it has, nor do the values
	// that differ.
	function original(box, input) {
		var now = input.closest(".cover-field") ? "" : (box.dataset.now || "").replace(/\r/g, "");
		return input.tagName === "SELECT" && now === "" ? "false" : now;
	}
	// Changing a field checks it, and only unchecking it stops it from being
	// set, which also puts back what it was. This is before what else listens
	// to the form, which is of what is checked.
	form.addEventListener("input", function (event) {
		var target = event.target;
		if (target.dataset.field !== undefined) {
			var input = form.elements[target.dataset.field];
			if (!target.checked) input.value = original(target, input);
			// What sets a cover is only shown once it is checked.
			else if (input.closest(".cover-field")) input.focus();
			return;
		}
		var box = target.name ? form.elements["set-" + target.name] : null;
		if (box) box.checked = true;
	});
	function update() {
		var text = command.dataset.base;
		var any = false;
		var count = 0;
		form.querySelectorAll("[data-field]").forEach(function (box) {
			var input = form.elements[box.dataset.field];
			// A value that changes the field (see changes) is marked.
			var changed = box.checked && changes(box, input);
			input.classList.toggle("changed", changed);
			input.closest(".field").classList.toggle("differs", changed);
			if (changed) count++;
			if (box.dataset.field === "tracklist") showLines(box, input);
			if (box.checked) {
				any = true;
				text += " -set-" + box.dataset.field + "=" + shellQuote(input.value);
			}
		});
		var organize = document.getElementById("organize");
		if (organize && organize.checked && !organize.disabled) text += " --organize";
		showPath();
		command.textContent = text;
		save.disabled = !any;
		document.getElementById("count").textContent = count === 0 ? "No changes" : count + (count === 1 ? " change" : " changes");
	}
	// The tracklist is drawn by the backdrop under its textarea, with each part
	// of a track in its color and what differs from the same track now (see
	// pairTracks) highlighted. What differs is also listed under it.
	function draw(parent, line, marks) {
		var at = 0;
		trackSpans(line).forEach(function (span) {
			var element = parent;
			if (span[0]) {
				element = document.createElement("span");
				element.className = "tk-" + span[0];
				parent.appendChild(element);
			}
			var end = at + span[1].length;
			marks.concat([[line.length, line.length]]).forEach(function (mark) {
				var from = Math.max(at, Math.min(mark[0], end));
				var to = Math.max(from, Math.min(mark[1], end));
				if (from > at) element.appendChild(document.createTextNode(line.slice(at, from)));
				if (to > from) {
					var shown = document.createElement("mark");
					shown.textContent = line.slice(from, to);
					element.appendChild(shown);
				}
				at = to;
			});
		});
	}
	function showLines(box, input) {
		var field = input.closest(".field");
		var backdrop = field.querySelector(".backdrop pre");
		var changes = document.getElementById("changes");
		var all = document.getElementById("all-lines").checked;
		var loved = field.dataset.loved.split(",");
		var value = input.value.replace(/\r/g, "");
		var compared = box.checked && box.dataset.now !== undefined;
		var pairs = pairTracks((box.dataset.now === undefined ? value : box.dataset.now).replace(/\r/g, ""), value);
		var of = {};
		pairs.forEach(function (pair) { if (pair.now) of[pair.now.line] = pair; });
		backdrop.textContent = "";
		value.split("\n").forEach(function (line, i) {
			var pair = of[i];
			draw(backdrop, line, compared && pair ? pair.nowMarks : []);
			if (pair && pair.was && pair.same && loved.indexOf(String(pair.was.number)) >= 0) {
				var love = document.createElement("span");
				love.className = "tk-love";
				love.textContent = " #love";
				// The red of a line that can not be read is as wide as the editor.
				var last = backdrop.lastChild;
				(last && last.className === "tk-invalid" ? last : backdrop).appendChild(love);
			}
			backdrop.appendChild(document.createTextNode("\n"));
		});
		scrollLines(input, backdrop);

		changes.hidden = !compared;
		if (!compared) return;
		var count = pairs.filter(function (pair) { return pair.kind !== "same"; }).length;
		changes.querySelector(".about").textContent = count === 0 ? "No tracks changed" : count + (count === 1 ? " track changed" : " tracks changed");
		var list = changes.querySelector(".list");
		list.textContent = "";
		function row(kind, was, now, track, marks) {
			var made = document.createElement("div");
			made.className = "row is-" + kind;
			[was ? was.number : "", now ? now.number : "", kind === "same" ? "" : kind].forEach(function (text) {
				var cell = document.createElement("span");
				cell.className = "at";
				cell.textContent = text;
				made.appendChild(cell);
			});
			var text = document.createElement("span");
			text.className = "text";
			draw(text, track.text, marks);
			made.appendChild(text);
			if (now) {
				made.dataset.line = now.line;
				made.title = "Go to the track";
			}
			list.appendChild(made);
		}
		pairs.forEach(function (pair) {
			if (pair.kind === "same") {
				if (all) row("same", pair.was, pair.now, pair.now, []);
			} else if (pair.kind === "changed") {
				row("was", pair.was, null, pair.was, pair.wasMarks);
				row("now", null, pair.now, pair.now, pair.nowMarks);
			} else {
				row(pair.kind, pair.was, pair.now, pair.now || pair.was, []);
			}
		});
		list.hidden = list.children.length === 0;
	}
	// The backdrop is moved as the textarea scrolls.
	function scrollLines(input, backdrop) {
		backdrop.style.transform = "translate(" + -input.scrollLeft + "px, " + -input.scrollTop + "px)";
	}
	var lines = form.querySelector(".lines-edit textarea");
	if (lines) {
		lines.addEventListener("scroll", function () {
			scrollLines(lines, form.querySelector(".backdrop pre"));
		});
		document.getElementById("changes").addEventListener("click", function (event) {
			var row = event.target.closest(".row[data-line]");
			if (!row || String(getSelection()) !== "") return;
			var before = lines.value.split("\n").slice(0, Number(row.dataset.line));
			var start = before.join("\n").length + (before.length > 0 ? 1 : 0);
			var end = lines.value.indexOf("\n", start);
			lines.focus({ preventScroll: true });
			lines.setSelectionRange(start, end < 0 ? lines.value.length : end);
			lines.scrollLeft = 0;
			// The page is what scrolls, as all of the lines are shown.
			var top = lines.getBoundingClientRect().top + before.length * parseFloat(getComputedStyle(lines).lineHeight);
			window.scrollBy({ top: top - window.innerHeight / 2 });
		});
	}
	// Where the file would be moved to is of the fields that are checked, a
	// moment after they change (see path_section).
	var paths = document.getElementById("paths");
	var timer = null;
	var asked = null;
	// Each character of the new path that is not the one at the same place of
	// the path now is highlighted, as path_diff_html does.
	function showDiff(shown, from, to) {
		var before = Array.from(from);
		shown.textContent = "";
		var run = "";
		var differs = false;
		function flush() {
			if (run === "") return;
			if (differs) {
				var span = document.createElement("span");
				span.className = "diff";
				span.textContent = run;
				shown.appendChild(span);
			} else {
				shown.appendChild(document.createTextNode(run));
			}
			run = "";
		}
		Array.from(to).forEach(function (c, i) {
			var d = i >= before.length || before[i] !== c;
			if (d !== differs) flush();
			differs = d;
			run += c;
		});
		flush();
	}
	function showPath() {
		if (!paths) return;
		var params = new URLSearchParams();
		params.set("key", paths.dataset.key);
		form.querySelectorAll("[data-field]").forEach(function (box) {
			if (box.checked) params.set("set-" + box.dataset.field, form.elements[box.dataset.field].value);
		});
		var address = "/edit/mixes/path?" + params.toString();
		if (address === asked) return;
		asked = address;
		clearTimeout(timer);
		timer = setTimeout(function () {
			fetch(address).then(function (response) {
				return response.ok ? response.text() : null;
			}).then(function (to) {
				if (to === null || address !== asked) return;
				showDiff(document.getElementById("new-path"), paths.dataset.from, to);
				paths.classList.toggle("differs", to !== paths.dataset.from);
			});
		}, 250);
	}
	// The image that the cover would be set to, which is read by the app as
	// it would be when it is saved, as it is typed or filled in.
	var coverInput = form.querySelector(".cover-field input[type=text]");
	var coverImage = form.querySelector(".cover-new img");
	var coverNone = form.querySelector(".cover-new .none");
	var coverProblem = form.querySelector(".cover-new .problem");
	var coverTimer = null;
	var coverShown = null;
	function showCover() {
		if (!coverInput) return;
		var source = coverInput.value.trim();
		if (source === coverShown) return;
		coverShown = source;
		clearTimeout(coverTimer);
		coverProblem.hidden = true;
		coverNone.hidden = source !== "";
		if (source === "") {
			coverImage.hidden = true;
			coverImage.removeAttribute("src");
			return;
		}
		coverTimer = setTimeout(function () {
			coverImage.onload = function () { coverImage.hidden = false; };
			coverImage.onerror = function () { coverImage.hidden = true; coverProblem.hidden = false; };
			coverImage.src = "/cover-preview?source=" + encodeURIComponent(source);
		}, 400);
	}
	form.addEventListener("input", showCover);
	form.addEventListener("change", showCover);
	window.addEventListener("pageshow", showCover);
	showCover();
	// A form is only sent once (such as with a double click), until the page
	// is gone back to.
	var sent = false;
	form.addEventListener("submit", function (event) {
		if (sent || (remove && event.submitter === remove && !confirm("Remove " + remove.dataset.what + "?"))) {
			event.preventDefault();
			return;
		}
		sent = true;
		// After the form has what it sends.
		setTimeout(function () {
			save.disabled = true;
			if (remove) remove.disabled = true;
		});
	});
	window.addEventListener("pageshow", function () {
		sent = false;
		if (remove) remove.disabled = false;
	});
	form.addEventListener("input", update);
	form.addEventListener("change", update);
	// The browser keeps what was in the form when the page is gone back to.
	window.addEventListener("pageshow", update);
	update();
})();
'

// save_edit changes the one of a kind that has a key to what the edit page
// sent, by running the command that the page showed. Then it goes back to where
// it was edited from.
fn (mut app App) save_edit(tabs Tabs, kind Kind, form urllib.Values) Response {
	target := EditTarget{
		key:   form.get('key') or { '' }
		query: query_text(form.get('q') or { '' })
	}
	find_rows(app.db_path, kind, target) or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('Nothing to edit', err.msg())
		}
	}
	from := form.get('from') or { '' }
	mut enabled := map[string]string{}
	mut sets := []SetArg{}
	for field in form_order(edit_fields(find_fields(app.db_path, kind))) {
		// A field is in the form by the name that sets it.
		name := field.short_name()
		if _ := form.get('set-${name}') {
			// A browser sends the end of a line as two characters.
			value := (form.get(name) or { '' }).replace('\r\n', '\n')
			enabled[name] = value
			sets << SetArg{name, value}
		}
	}
	// A checkbox that isn't checked isn't sent.
	move_files := kind.writes_files() && (form.get('organize') or { '' }) != ''
	keep_page := kind.name == 'mixes' && !target.is_bulk()
		&& (form.get('keep-page') or { '' }) != ''
	if (form.get('remove') or { '' }) != '' {
		run_turnip(remove_command(app.db_path, kind, target)) or {
			return app.edit_page(tabs, kind, target, from, enabled, err.msg(),
				organize_off: !move_files
			)
		}

		// What was removed has no page to go back to.
		return redirect(if from.starts_with('/views/') { from } else { '/' })
	}
	// The page of the tracklist that filled in the edit page is kept first, as
	// turnip import does (see import_page).
	if keep_page {
		if page := app.sent_pages[target.key] {
			app.keep_sent_page(target.key, page) or {
				return app.edit_page(tabs, kind, target, from, enabled, err.msg(),
					organize_off: !move_files
					sent_page:    true
				)
			}
			app.sent_pages.delete(target.key)
		}
	}
	if sets.len > 0 {
		command := edit_command(app.db_path, kind, target, sets, organize: move_files)

		return app.start_save(saved_address(tabs, kind, target, from), fn [app, tabs, kind, target, from, enabled, move_files, command] (mut conn net.TcpConn) {
			app.stream_save(mut conn, tabs, kind, target, from, enabled, move_files,
				command)
		})
	}

	return redirect(saved_address(tabs, kind, target, from))
}

// start_save is the answer to a form that saves something: a redirect to the
// page that runs it (see run_save), rather than running it as the answer to the
// form. Reloading that page, going back to it, or posting the form twice then
// can't save it again, as each save runs once. back is where that page goes
// when it's loaded again after it ran.
fn (mut app App) start_save(back string, run fn (mut conn net.TcpConn)) Response {
	id := rand.hex(16)
	app.saves[id] = PendingSave{
		run:  run
		back: back
	}

	return redirect('/saving/${id}')
}

// run_save is the page of a save (see start_save), which runs it the first time
// it's loaded. After that it only says that it was saved.
fn (mut app App) run_save(tabs Tabs, id string) Response {
	if save := app.saves[id] {
		app.saves.delete(id)
		app.saved[id] = save.back
		return Response{
			stream: save.run
		}
	}
	back := app.saved[id] or {
		return Response{
			status: '404 Not Found'
			body:   tabs.message('Nothing to save', 'There is no save ${id}.')
		}
	}

	return Response{
		body: tabs.shell('Already saved', '', '', '<p class="status">This was already saved, so it was not saved again. <a href="${esc(back)}">Go back</a></p>')
	}
}

// keep_sent_page keeps the page of a tracklist that the bookmarklet sent as
// the page of a mix, with the same command as from a shell (turnip import ID
// FILE).
fn (app App) keep_sent_page(id string, page string) ! {
	file := os.join_path(os.temp_dir(), 'turnip-page-${id}-${os.getpid()}.html')
	os.write_file(file, page)!
	defer {
		os.rm(file) or {}
	}
	mut args := ['import']
	if app.db_path != default_db_path {
		args << ['--db', app.db_path]
	}
	args << [id, file]
	run_turnip(args)!
}

// saved_address is where the edit page goes after it's saved: back to the view
// it came from (only a view, as the address is from the form), or the page of
// a mix that was edited, which has the tracklist.
fn saved_address(tabs Tabs, kind Kind, target EditTarget, from string) string {
	if from.starts_with('/views/') {
		return from
	}
	if kind.name == 'mixes' && !target.is_bulk() {
		return tabs.mix_address(target.key) or { '/' }
	}

	return '/'
}

// progress_html is the progress on the page of stream_save, which progress_js
// changes with each line of progress of the command (see ProgressLine).
const progress_html = '<div class="progress"><progress id="bar"></progress><p class="status" id="progress">Saving…</p></div>'

const progress_js = '<script>function progress(done, total, text) { var bar = document.getElementById("bar"); bar.max = total; bar.value = done; document.getElementById("progress").textContent = text; }</script>\n'

// stream_save is the page of the edit page while it's saved, which can take a
// while as each mix has its file written: it runs the command, and shows its
// progress (such as "Updating 3 of 15, 0:12 left" with a bar) as it goes. Then
// it goes to where the edit page goes after it's saved, or it's the edit page
// with what went wrong.
fn (app App) stream_save(mut conn net.TcpConn, tabs Tabs, kind Kind, target EditTarget, from string, enabled map[string]string, move_files bool, command []string) {
	conn.write_string(tabs.shell('Saving', '', '', progress_html) + progress_js) or { return }
	stream_command(command, fn [mut conn] (line ProgressLine) {
		conn.write_string('<script>progress(${line.done}, ${line.total}, ${js_string(line.text())})</script>\n') or {}
	}) or {
		page := app.edit_page(tabs, kind, target, from, enabled, err.msg(),
			organize_off: !move_files
		).body
		// The page is replaced once it has loaded, as writing to it before
		// then adds to it.
		conn.write_string('<script>addEventListener("load", function () { document.open(); document.write(${js_string(page)}); document.close(); });</script>\n') or {}
		return
	}
	conn.write_string('<script>location.replace(${js_string(saved_address(tabs, kind, target, from))})</script>\n') or {}
}

// js_string is a string in JavaScript, which can be in a script of a page.
fn js_string(s string) string {
	return json2.encode(s).replace('</', '<\\/')
}

fn esc(s string) string {
	return html.escape(s)
}

// Tabs is the views of the app, which are its tabs.
struct Tabs {
	views []View
	// counts is how many rows each view has, by its ID. It doesn't have the
	// views that couldn't be counted.
	counts map[string]int
	// address is the host and port of the app for the bookmarklet, which is
	// left out without it.
	address string
	// listens is how many listens each mix has, by its ID, for a view that has
	// the ticks (see listen_counts).
	listens map[string]int
}

// message is a page that only says something, such as what went wrong.
fn (t Tabs) message(title string, text string) string {
	return t.shell(title, '', '', '<p class="status">${esc(text)}</p>')
}

// bookmarklet is the address of a bookmark that sends the whole page of a
// tracklist that it's used on (as the browser has it, after its scripts) to
// the app, in a form so that the browser goes to the answer. The app reads it
// (see parse_tracklist_page) and keeps it (see keep_tracklist_page).
fn (t Tabs) bookmarklet() string {
	return 'javascript:(function(){var f=document.createElement("form");f.method="post";f.action="http://${t.address}/import";f.acceptCharset="utf-8";var i=document.createElement("textarea");i.name="page";i.value=document.documentElement.outerHTML;f.appendChild(i);f.style.display="none";document.body.appendChild(f);f.submit()})()'
}

// address is where a condition of a kind is listed: the view that a link to
// that kind goes to, with its query with the condition (see with_condition).
// It's none if there is no view of that kind, so there is nothing to link to.
fn (t Tabs) address(kind Kind, where string) ?string {
	view := target_view(t.views, kind.name)?

	return query_address(view.path(), with_condition(view.query, where))
}

// mix_address is where a mix is listed on its own.
fn (t Tabs) mix_address(id string) ?string {
	return t.address(mixes_kind, equals('mix_id', id))
}

// query_text is a query as it is from a form, where a browser sends the end of
// a line as two characters.
fn query_text(query string) string {
	return query.replace('\r\n', '\n').trim_space()
}

// query_address is the address of a view with a query that isn't its own.
fn query_address(path string, query string) string {
	return '${path}?q=${urllib.query_escape(query)}'
}

// view_page is a view: the rows of a query in a table, which is the same as
// the command of its kind, such as "turnip mixes". Another query than the one
// of the view (such as from a link) doesn't change the view. The query of the
// view is how many rows the view has now (see View.row_count).
fn (app App) view_page(tabs Tabs, view View, query string) string {
	return app.show_view(tabs, view, query, false)
}

// run_page is a view with a query that was run, which becomes the query of the
// view if it runs, with how many rows it has (see save_view_result). One that
// doesn't is shown with what is wrong with it, and the view isn't changed.
fn (app App) run_page(tabs Tabs, view View, query string) string {
	return app.show_view(tabs, view, query, true)
}

// show_view is a view with all of the rows of a query (which can have its own
// LIMIT, OFFSET or FETCH), and is the view_page or run_page of it.
fn (app App) show_view(tabs Tabs, view View, given string, run bool) string {
	kind := kind_of(view.kind) or {
		return tabs.message('No tab', '"${view.kind}" is not a type of tab')
	}
	// What is run and shown is always a whole SELECT (see view_query_for).
	query := view_query_for(app.db_path, kind, given) or {
		return tabs.render(kind, view, given, err.msg(), QueryResult{}, none, find_fields(app.db_path,
			kind))
	}
	result := run_query(app.db_path, query) or {
		return tabs.render(kind, view, query, err.msg(), QueryResult{}, none, find_fields(app.db_path,
			kind))
	}
	listed := listed_count(app.db_path, kind, query, result.rows.len)
	has_ticks := result.columns.any(kind.field_kind(it) == .listened)
	listens := if has_ticks {
		listen_counts(app.db_path) or { map[string]int{} }
	} else {
		map[string]int{}
	}
	if !run && query.trim_space() != view.query {
		with_listens := Tabs{
			...tabs
			listens: listens
		}
		return with_listens.render(kind, view, query, '', result, listed, find_fields(app.db_path,
			kind))
	}

	saved := save_view_result(app.db_path, view, query, result.rows.len) or { view }
	mut counts := tabs.counts.clone()
	counts[view.id] = result.rows.len
	with_count := Tabs{
		...tabs
		views:   tabs.views.map(if it.id == view.id { saved } else { it })
		counts:  counts
		listens: listens
	}

	return with_count.render(kind, saved, query, '', result, listed, find_fields(app.db_path,
		kind))
}

// listed_count is how many of a kind the condition of a query lists (see
// where_condition), which is what "Bulk edit" and "Organize" are of. It's how
// many rows it has (rows) unless it has a LIMIT or the like, when they are
// counted. It's none if they can't be.
fn listed_count(db_path string, kind Kind, query string, rows int) ?int {
	if clause_words(query.trim_space(), ['group', 'having', 'limit', 'offset', 'fetch'],
		0) == none {
		return rows
	}
	result := run_query(db_path, 'SELECT COUNT(*) FROM ${kind.name} WHERE ${where_condition(query)}') or {
		return none
	}

	return result.rows[0][0].text.int()
}

// of_count is a number of a kind, such as "4 mixes" or "1 mix", or only the
// kind (such as "mixes") without a number.
fn of_count(kind Kind, count ?int) string {
	n := count or { return kind.name }
	return if n == 1 { '1 ${kind.one}' } else { '${n} ${kind.name}' }
}

// love_html is a heart for what is loved.
fn love_html(loved bool) string {
	return if loved { '<span title="Loved">❤️</span>' } else { '' }
}

// love_button is a heart that loves something when it's clicked, or doesn't
// any more if it is loved. from is the page to go back to.
fn love_button(kind Kind, key string, loved bool, from string) string {
	button := if loved {
		'<button class="heart on" type="submit" name="loved" value="false" title="Loved. Click to not love it any more.">❤️</button>'
	} else {
		'<button class="heart" type="submit" name="loved" value="true" title="Love it">❤️</button>'
	}

	return '<form method="post" action="/loved"><input type="hidden" name="kind" value="${kind.name}"><input type="hidden" name="key" value="${esc(key)}"><input type="hidden" name="from" value="${esc(from)}">${button}</form>'
}

// listened_html is a tick for what was listened to.
fn listened_html(listened bool) string {
	return if listened { '<span title="Listened to">✅</span>' } else { '' }
}

// listened_button is a tick of how many listens something has. It adds the
// first one (which is now) when it's clicked, and then opens the menu that
// changes them (see mark_js). from is the page to go back to.
fn listened_button(kind Kind, key string, count int, from string) string {
	button := if count > 0 {
		title := if count == 1 { 'Listened to' } else { 'Listened to ${count} times' }
		'<button class="tick on" type="submit" name="listened" value="true" data-count="${count}" title="${title}. Click to change it.">✅ x${count}</button>'
	} else {
		'<button class="tick" type="submit" name="listened" value="true" data-count="0" title="Not listened to. Click to add a listen.">✅ x0</button>'
	}

	return '<form method="post" action="/listened"><input type="hidden" name="kind" value="${kind.name}"><input type="hidden" name="key" value="${esc(key)}"><input type="hidden" name="from" value="${esc(from)}">${button}</form>'
}

// cover_html is the image of a cover, or nothing if there isn't one.
fn cover_html(id string) string {
	if !is_cover_id(id) {
		return ''
	}

	return '<img src="/covers/${id}" alt="" width="40" height="40" loading="lazy">'
}

// Jump is a link from a value of a row to a new view of another kind, with
// what has the same value (such as the tracks of the artist of a track of a
// tracklist), which is after the value. value is what the new view is named
// after.
struct Jump {
	kind      Kind
	condition string
	value     string
}

// first_text is the first of texts that isn't empty.
fn first_text(texts []string) string {
	for text in texts {
		if text != '' {
			return text
		}
	}

	return ''
}

// filter is the condition of the view of a row that lists what has the same
// value of a column as the row, or none for a value that doesn't. The mix of a
// row of a tracklist is by its ID, when the query selects it.
fn filter(kind Kind, result QueryResult, row int, column string) ?string {
	text := result.text(row, column)?
	// What isn't a field of the view (such as COUNT(*)) can't be listed by.
	if !kind.fields.any(it.name == column) {
		return none
	}
	if kind.field_kind(column) in [.cover, .loved, .listened, .id, .urls, .textbox, .labels, .genres] {
		return none
	}
	if text == '' && !shows_empty(kind, column) {
		return none
	}
	// A count lists what has as many (such as WHERE label_track_count = 0), and
	// what it counts is its arrow (see jumps). Another number (such as a
	// duration) isn't a link.
	if kind.field_kind(column).is_number() {
		if column.ends_with('_count') && text != '' {
			return '${column} = ${text}'
		}
		return none
	}
	return equals(column, text)
}

// counted_by is the count that a duration of a kind is of (such as
// artist_mix_count for artist_mix_duration), or else the column.
fn counted_by(kind Kind, column string) string {
	if column.ends_with('_duration') {
		count := column.all_before_last('_duration') + '_count'
		if kind.fields.any(it.name == count) {
			return count
		}
	}
	return column
}

// shows_empty is if an empty value of a column is shown as something (see
// Tabs.cell), which is only a name that isn't known (ID), which is what it
// links to. An empty value is otherwise blank, without links.
fn shows_empty(kind Kind, column string) bool {
	return kind.field_kind(column) == .name
}

// name_jumps are the fields that are the name of one of a kind (such as the
// artist of a mix), by the kind.
const name_jumps = {
	'file_artist':       'artists'
	'file_album_artist': 'artists'
	'track_artist':      'artists'
	'file_grouping':     'groupings'
}

// jumps are the links of a value of a row to the views of the other kinds (see
// Jump):
//
//   - A field of another kind than the row goes to that kind, with the same
//     value.
//   - A name (such as mix_artist) goes to what has it (the artist), and the
//     name of an artist, a genre, a grouping or a label goes to the mixes or
//     the tracks that have it.
//   - A count (such as artist_mix_count) goes to what was counted, unless it's
//     0, and so does its duration (such as artist_mix_duration, see
//     counted_by).
//
// A link that needs another column of the row (such as the ID) is only there
// when the query selects it.
fn jumps(kind Kind, result QueryResult, row int, column string) []Jump {
	text := result.text(row, column) or { return [] }
	field_kind := kind.field_kind(column)
	if field_kind in [.cover, .loved, .listened, .id, .urls, .textbox, .labels, .genres] {
		return []
	}
	if field_kind == .number && text.int() == 0 && column.ends_with('_count') {
		return []
	}
	if field_kind == .duration && text.f64() == 0 {
		return []
	}
	if text == '' && !shows_empty(kind, column) {
		return []
	}
	key := fn [result, row] (column string) string {
		return result.text(row, column) or { '' }
	}
	mut found := []Jump{}
	if of := owner(column) {
		if of.name != kind.name && of.fields.any(it.name == column) {
			found << Jump{of, equals(column, text), text}
		}
	}
	if name := name_jumps[column] {
		if text != '' {
			to := kind_of(name) or { return found }
			found << Jump{to, equals(to.key, text), text}
		}
	}
	match counted_by(kind, column) {
		'artist_name' {
			found << Jump{mixes_kind, '${equals('file_artist', text)} OR ${equals('file_album_artist', text)}', text}
			found << Jump{tracks_kind, equals('track_artist', text), text}
		}
		'artist_mix_count' {
			found << Jump{mixes_kind, '${equals('file_artist', key('artist_name'))} OR ${equals('file_album_artist', key('artist_name'))}', key('artist_name')}
		}
		'artist_track_count' {
			found << Jump{tracks_kind, equals('track_artist', key('artist_name')), key('artist_name')}
		}
		'genre_name', 'genre_mix_count' {
			found << Jump{mixes_kind, genre_condition(key('genre_name')), key('genre_name')}
		}
		'grouping_name', 'grouping_mix_count' {
			found << Jump{mixes_kind, equals('file_grouping', key('grouping_name')), key('grouping_name')}
		}
		'grouping_track_count' {
			found << Jump{tracks_kind, grouping_tracks_condition(key('grouping_name')), key('grouping_name')}
		}
		'label_name', 'label_track_count' {
			if column == 'label_track_count' || key('label_name') != '' {
				found << Jump{tracks_kind, label_condition(key('label_name')), key('label_name')}
			}
		}
		'mix_track_count' {
			found << Jump{tracks_kind, mix_tracks_condition(key('mix_id')), first_text([
				key('mix_display_name'),
				key('file_title'),
				key('mix_id'),
			])}
		}
		'track_mix_count' {
			found << Jump{mixes_kind, track_mixes_condition(key('track_id')), first_text([
				key('track_title'),
				key('track_id'),
			])}
		}
		else {}
	}

	// What needs a column that the query doesn't select isn't a link.
	needs := {
		'artist_mix_count':     'artist_name'
		'artist_track_count':   'artist_name'
		'genre_mix_count':      'genre_name'
		'grouping_mix_count':   'grouping_name'
		'grouping_track_count': 'grouping_name'
		'label_track_count':    'label_name'
		'mix_track_count':      'mix_id'
		'track_mix_count':      'track_id'
	}
	if need := needs[counted_by(kind, column)] {
		if result.index(need) < 0 {
			return []
		}
	}

	return found
}

// jump_html is the links of jumps, after a value. Each is an arrow, which
// says what kind it goes to when it's pointed at, and opens a new view of it
// (see jump_address).
fn (t Tabs) jump_html(found []Jump) string {
	mut links := ''
	for jump in found {
		links += ' <a class="jump" href="${esc(jump_address(jump))}" title="A new tab of the ${esc(jump.kind.name)} that have it" rel="nofollow">↗</a>'
	}

	return links
}

// jump_address is where a jump goes: a new view of its kind, which is named
// after its value (such as "Artists: Above & Beyond"), with the default query
// of the kind with its condition (see view_query_for).
fn jump_address(jump Jump) string {
	value := if jump.value == '' { unknown_name } else { jump.value }
	name := '${jump.kind.name.capitalize()}: ${value}'

	return '/views/new?type=${urllib.query_escape(jump.kind.name)}&name=${urllib.query_escape(name)}&q=${urllib.query_escape(jump.condition)}'
}

// entity_class is the class that has the color of what a column is, such as
// of-artist, which is the same on every page. It's empty for a column that isn't
// the name of anything that has a color.
fn entity_class(column string) string {
	return match column {
		'artist_name', 'file_artist', 'file_album_artist', 'mix_artist', 'track_artist' {
			'of-artist'
		}
		'track_version' {
			'of-version'
		}
		'label_name', 'track_labels' {
			'of-label'
		}
		'genre_name', 'file_genre', 'mix_genre' {
			'of-genre'
		}
		'grouping_name', 'file_grouping' {
			'of-grouping'
		}
		'file_comment' {
			'of-comment'
		}
		else {
			''
		}
	}
}

// class_html is the class attribute of an element, which it only has if any of
// the classes isn't empty.
fn class_html(classes ...string) string {
	names := classes.filter(it != '')

	return if names.len == 0 { '' } else { ' class="${names.join(' ')}"' }
}

// cell is a value of a row as a cell of the table. query is what the view
// shows, which a link of a value lists the rows of that have it (see
// with_condition). here is the address of the page, which is where the page
// that edits a mix goes back to.
fn (t Tabs) cell(kind Kind, view View, query string, result QueryResult, row int, i int, here string) string {
	name := result.columns[i]
	text := result.rows[row][i].text
	field_kind := kind.field_kind(name)
	match field_kind {
		.cover {
			return '<td class="cover">${cover_html(text)}</td>'
		}
		.loved {
			// The heart sets it, which needs to know what the row is.
			key := result.text(row, kind.key) or {
				return '<td class="loved">${love_html(is_true(text))}</td>'
			}

			return '<td class="loved">${love_button(kind, key, is_true(text), here)}</td>'
		}
		.listened {
			key := result.text(row, kind.key) or {
				return '<td class="loved">${listened_html(is_true(text))}</td>'
			}

			count := if is_true(text) { t.listens[key] or { 1 } } else { 0 }

			return '<td class="loved">${listened_button(kind, key, count, here)}</td>'
		}
		.id {
			// An ID isn't shown: it's the link to where the row is edited.
			if text == '' {
				return '<td class="find"></td>'
			}

			return '<td class="find"><a href="${esc(edit_address(kind, text, here))}" title="Change the ${esc(kind.one)}" aria-label="Edit">✏️</a></td>'
		}
		.labels {
			// Each label lists what has it in the same view, and links to the
			// label.
			return '<td${class_html(entity_class(name))}>${split_labels(text).map(fn [t, view, query] (label string) string {
				return '<a href="${esc(query_address(view.path(), with_condition(query, label_condition(label))))}">${esc(label)}</a>${t.jump_html([
					Jump{labels_kind, equals('label_name', label), label},
				])}'
			}).join(esc(label_separator))}</td>'
		}
		.genres {
			// Each genre lists what has it in the same view, and links to the
			// genre.
			return '<td${class_html(entity_class(name))}>${split_genres(text).map(fn [t, view, query] (genre string) string {
				return '<a href="${esc(query_address(view.path(), with_condition(query, genre_condition(genre))))}">${esc(genre)}</a>${t.jump_html([
					Jump{genres_kind, equals('genre_name', genre), genre},
				])}'
			}).join(esc(genre_separator))}</td>'
		}
		.urls {
			return '<td class="urls">${text.split('\n').filter(it != '').map(url_html(it)).join('<br>')}</td>'
		}
		else {}
	}

	content := if field_kind == .name && text == '' {
		unknown_html
	} else if field_kind == .version {
		version_html(text)
	} else {
		// The same as it's printed by the command.
		esc(kind.shown(name, result.rows[row][i]))
	}
	class := if field_kind.is_number() {
		'number'
	} else if field_kind in [.date, .timestamp] || name.ends_with('_path') {
		'detail'
	} else if (name == kind.key && field_kind != .id) || name.ends_with('_title')
		|| name == 'mix_name' || name == 'mix_display_name' {
		'title'
	} else {
		''
	}
	// The value lists what has the same in this view, and what it is of
	// links after it.
	linked := if condition := filter(kind, result, row, name) {
		'<a href="${esc(query_address(view.path(), with_condition(query, condition)))}">${content}</a>'
	} else {
		content
	}

	return '<td${class_html(class, entity_class(name))}>${linked}${t.jump_html(jumps(kind, result, row, name))}</td>'
}

// can_be_empty is if a column of a view is text that can be empty (see
// schema), which the menu of the column lists by (see column_menu). A
// number is 0 instead, and what is true or false is neither.
fn can_be_empty(kind Kind, column string) bool {
	if !kind.fields.any(it.name == column) {
		return false
	}
	field_kind := kind.field_kind(column)

	return !field_kind.is_number() && field_kind !in [.loved, .listened, .id]
}

// column_menu is the menu of a column of a view, after its name: what
// changes the query to remove it, to be in its order (from the smallest or
// from the largest), or to move it one place to the left or to the right of
// the columns that are shown, and what lists the rows where it's empty or isn't
// (see can_be_empty). A column of text also has a filter, which lists the rows
// where it has some text (see filtered_query). What can't be done isn't in it.
fn column_menu(kind Kind, view View, query string, column string, shown []string, columns_address fn (ColumnChange) ?string) string {
	mut items := []string{}
	item := fn (address string, text string) string {
		return '<a class="item" href="${esc(address)}">${esc(text)}</a>'
	}
	if address := columns_address(ColumnChange{ remove: column }) {
		items << item(address, 'Remove')
	}
	items << item(query_address(view.path(), sorted_query(query, column, false)), 'Sort ascending')
	items << item(query_address(view.path(), sorted_query(query, column, true)), 'Sort descending')
	if can_be_empty(kind, column) {
		// Enter in the filter lists the rows where the column has its text.
		items << '<form class="filter" method="get" action="${esc(view.path())}"><input type="hidden" name="q" value="${esc(query)}"><input type="hidden" name="filter_column" value="${esc(column)}"><input type="search" name="filter" placeholder="Filter" aria-label="Filter ${esc(column)}"></form>'
		items << item(query_address(view.path(), with_condition(query, "${column} = ''")), 'Is empty')
		items << item(query_address(view.path(), with_condition(query, "${column} <> ''")), 'Is not empty')
	}
	// Left is after the one two before it (or the start), and right is after
	// the one after it.
	i := shown.index(column)
	if i > 0 {
		after := if i >= 2 { shown[i - 2] } else { '' }
		if address := columns_address(ColumnChange{ move: column, after: after }) {
			items << item(address, 'Move left')
		}
	}
	if i >= 0 && i < shown.len - 1 {
		if address := columns_address(ColumnChange{ move: column, after: shown[i + 1] }) {
			items << item(address, 'Move right')
		}
	}

	return ' <details class="menu column"><summary title="Change the column">▾</summary><div>${items.join('')}</div></details>'
}

// url_html is an address as a link that opens in another tab. Only an address
// of the web is a link.
fn url_html(address string) string {
	if !address.starts_with('http://') && !address.starts_with('https://') {
		return esc(address)
	}

	return '<a href="${esc(address)}" target="_blank" rel="noopener">${esc(address)}</a>'
}

// view_counts is how many rows each view had when its query was last run (see
// View.row_count), by its ID. A view that hasn't been counted isn't in it.
fn view_counts(views []View) map[string]int {
	mut counts := map[string]int{}
	for view in views {
		if n := view.row_count {
			counts[view.id] = n
		}
	}

	return counts
}

// type_class is the class that has the color of a type, which is the color of its
// names (see entity_class). Mixes and tracks have one that is only of the type,
// as their titles are the color of the text.
fn type_class(name string) string {
	return match name {
		'mixes' { 'of-mix' }
		'tracks' { 'of-track' }
		else { entity_class('${name.trim_string_right('s')}_name') }
	}
}

// shell is the HTML of a page of the app: the tabs, what is under them in the
// header, and the content. The tab of the current view has a menu to change
// it, and after the tabs is a menu that adds a view of a type.
fn (t Tabs) shell(title string, current string, header string, content string) string {
	mut links := []string{}
	for view in t.views {
		count := if view.id in t.counts { ' <span>(${t.counts[view.id]})</span>' } else { '' }
		class := type_class(view.kind)
		link := '<a href="${view.path()}"${class_html(class)}>${esc(view.name)}${count}</a>'
		links << if view.id == current {
			'<div${class_html('current', class)}>${link}${t.menu(view)}</div>'
		} else {
			link
		}
	}
	types := view_kinds.map('<button${class_html('item', type_class(it))} type="submit" name="type" value="${it}">${it.capitalize()}</button>').join('\n')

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
${search_html}
${links.join('\n')}
<details class="menu add">
<summary title="Add a tab">+</summary>
<div>
<form method="post" action="/views">
${types}
</form>
</div>
</details>
<a class="settings" href="/settings" title="Settings">Settings</a>
</nav>
${header}
</header>
<main>
${content}
</main>
<script>${app_js}${editor_js}${mark_js}${search_js}</script>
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
<form method="post" action="${view.path()}/duplicate"><button class="item" type="submit">Duplicate</button></form>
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

// mark_js sends a heart or a tick in the background instead of going to
// another page, and shows it as changed straight away (on every row of the page
// that is the same one), as it's taken to have worked. The rest of the page,
// such as when it was last listened to, is only changed by running the query
// again. If it didn't work, it goes back to how it was and says why.
//
// A tick that is on opens a menu that changes the listens. There is one menu
// for the page, as a page can have thousands of ticks.
const mark_js = r'
(function () {
	function showLoved(button, on) {
		button.classList.toggle("on", on);
		button.value = on ? "false" : "true";
		button.title = on ? "Loved. Click to not love it any more." : "Love it";
	}
	function countOf(button) { return Number(button.dataset.count); }
	function showListens(button, count) {
		button.classList.toggle("on", count > 0);
		button.dataset.count = count;
		button.textContent = "✅ x" + count;
		button.title = count === 0 ? "Not listened to. Click to add a listen." :
			(count === 1 ? "Listened to" : "Listened to " + count + " times") + ". Click to change it.";
	}
	// All of the same one on the page, such as a mix that is listed twice.
	function sameAs(form) {
		return Array.prototype.filter.call(
			document.querySelectorAll("form"),
			function (other) {
				return other.getAttribute("action") === form.getAttribute("action") &&
					other.elements["kind"] && other.elements["key"] &&
					other.elements["kind"].value === form.elements["kind"].value &&
					other.elements["key"].value === form.elements["key"].value;
			}).map(function (other) { return other.querySelector("button"); });
	}
	function send(button, value, show, now, was) {
		var form = button.form;
		var same = sameAs(form);
		var body = new URLSearchParams(new FormData(form));
		body.set(button.name, value);
		body.set("background", "true");
		same.forEach(function (other) { show(other, now); other.disabled = true; });
		fetch(form.action, { method: "POST", body: body }).then(function (response) {
			return response.text().then(function (text) {
				if (!response.ok) throw new Error(text);
			});
		}).catch(function (error) {
			same.forEach(function (other) { show(other, was); });
			alert("Not changed: " + error.message);
		}).then(function () {
			same.forEach(function (other) { other.disabled = false; });
		});
	}
	function listen(button, value) {
		var was = countOf(button);
		var now = value === "false" ? 0 : value === "undo" ? was - 1 : was + 1;
		send(button, value, showListens, now, was);
	}

	var menu = null;
	function closeMenu() {
		if (menu) menu.remove();
		menu = null;
	}
	function openMenu(button) {
		closeMenu();
		var count = countOf(button);
		menu = document.createElement("div");
		menu.className = "listens";
		function item(text, action) {
			var made = document.createElement("button");
			made.type = "button";
			made.className = "item";
			made.textContent = text;
			made.addEventListener("click", action);
			menu.appendChild(made);
			return made;
		}
		function change(value) {
			return function () {
				closeMenu();
				listen(button, value);
			};
		}
		var first = item("Listened again", change("true"));
		var on = item("Listened on…", function () {
			var form = document.createElement("form");
			var date = document.createElement("input");
			var add = document.createElement("button");
			var today = new Date();
			date.type = "date";
			date.required = true;
			date.setAttribute("aria-label", "The date that it was listened to");
			date.max = today.getFullYear() + "-" + String(today.getMonth() + 1).padStart(2, "0") + "-" + String(today.getDate()).padStart(2, "0");
			date.value = date.max;
			add.textContent = "Add";
			form.append(date, add);
			form.addEventListener("submit", function (event) {
				event.preventDefault();
				event.stopPropagation();
				change(date.value)();
			});
			on.replaceWith(form);
			date.focus();
		});
		if (count > 1) item("Remove last listen", change("undo"));
		item("Mark as not listened", function () {
			closeMenu();
			if (count > 1 && !confirm("Remove all " + count + " listens? Their dates can not be brought back.")) return;
			listen(button, "false");
		});
		document.body.appendChild(menu);
		var at = button.getBoundingClientRect();
		var below = at.bottom + menu.offsetHeight <= window.innerHeight;
		menu.style.left = Math.max(0, Math.min(at.left, window.innerWidth - menu.offsetWidth - 8)) + "px";
		menu.style.top = (below ? at.bottom : Math.max(0, at.top - menu.offsetHeight)) + "px";
		first.focus({ preventScroll: true });
	}
	document.addEventListener("pointerdown", function (event) {
		if (menu && !menu.contains(event.target)) closeMenu();
	});
	document.addEventListener("keydown", function (event) {
		if (event.key === "Escape") closeMenu();
	});
	window.addEventListener("scroll", closeMenu, true);
	window.addEventListener("resize", closeMenu);

	document.addEventListener("submit", function (event) {
		var button = event.target.querySelector("button.heart, button.tick");
		if (!button || !window.fetch) return;
		event.preventDefault();
		if (button.name === "loved") {
			var on = button.value === "true";
			send(button, button.value, showLoved, on, !on);
		} else if (countOf(button) > 0) {
			openMenu(button);
		} else {
			listen(button, "true");
		}
	});
})();
'

// editor_js is the editor of the query of a view. It shows the words of SQL in
// color (but not inside a string), is as high as the query, and runs the query
// with Ctrl+Enter or Cmd+Enter, as Enter is a new line.
const editor_js = r'
(function () {
	var query = document.getElementById("query");
	if (!query) return;
	var shown = document.getElementById("shown");
	var quote = String.fromCharCode(39);
	var strings = new RegExp("(" + quote + "[^" + quote + "]*" + quote + "?)");
	var words = /\b(SELECT|DISTINCT|FROM|WHERE|AND|OR|NOT|IN|IS|NULL|LIKE|BETWEEN|GROUP|ORDER|BY|HAVING|LIMIT|OFFSET|FETCH|ASC|DESC|NULLS|FIRST|LAST|AS|JOIN|LEFT|RIGHT|FULL|INNER|OUTER|CROSS|ON|USING|UNION|EXCEPT|INTERSECT|ALL|WITH|CASE|WHEN|THEN|ELSE|END|TRUE|FALSE)\b/gi;
	function escape(text) {
		return text.replace(/&/g, "&amp;").replace(/</g, "&lt;");
	}
	function update() {
		shown.innerHTML = query.value.split(strings).map(function (part, i) {
			return i % 2 ? escape(part) : escape(part).replace(words, "<b>$1</b>");
		}).join("") + "\n";
		// It grows with its lines up to 5 lines, and then scrolls,
		// with what is shown under it.
		var style = getComputedStyle(query);
		var most = parseFloat(style.lineHeight) * 5 + parseFloat(style.paddingTop) + parseFloat(style.paddingBottom);
		query.style.height = "auto";
		var height = Math.min(query.scrollHeight, Math.ceil(most));
		query.style.height = height + "px";
		query.classList.toggle("scrolls", query.scrollHeight > height + 1);
		shown.scrollTop = query.scrollTop;
	}
	query.addEventListener("scroll", function () {
		shown.scrollTop = query.scrollTop;
	});
	query.addEventListener("input", update);
	query.addEventListener("keydown", function (event) {
		if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
			event.preventDefault();
			query.form.requestSubmit(query.form.querySelector("button"));
		}
	});
	window.addEventListener("resize", update);
	update();
})();
'

// render is the HTML of a view with the rows of a query, or with the problem
// that there was with the query. query is the one that is shown, which is the
// one of the view unless it's from a link or it has a problem. "Run" makes it
// the one of the view (see App.run_page).
fn (t Tabs) render(kind Kind, view View, query string, problem string, result QueryResult, listed ?int, registry []FieldRow) string {
	// A query that isn't the one of the view is in the address to come back to,
	// and it can go back to the one of the view.
	changed := query.trim_space() != view.query.trim_space()
	reset := if changed { '<a class="clear" href="${view.path()}">Reset</a>' } else { '' }
	query_here := if changed { query_address(view.path(), query) } else { view.path() }
	here := query_here

	// The count is in the toolbar, and a problem is under it as it can be long.
	count := if problem != '' {
		''
	} else {
		'<span class="status">${result.rows.len} ${if result.rows.len == 1 { 'row' } else { 'rows' }}</span>'
	}
	shown_problem := if problem != '' { '<p class="problem">${esc(problem)}</p>' } else { '' }

	// What has a name is edited by it, which is a link after the columns as
	// the name is a column itself. An ID is the link (see Tabs.cell).
	named := kind.field_kind(kind.key) != .id && result.index(kind.key) >= 0
	// A column is added, removed or moved by changing the SELECT of the query
	// (see changed_columns), which is shown and isn't kept until it's run.
	columns_address := fn [view, query, result] (change ColumnChange) ?string {
		changed := changed_columns(query, result.columns, change)?

		return query_address(view.path(), changed)
	}
	mut head := ''
	for column in result.columns {
		field_kind := kind.field_kind(column)
		name := if field_kind in [.cover, .loved, .listened, .id] { '' } else { esc(column) }
		menu := column_menu(kind, view, query, column, result.columns, columns_address)
		head += if field_kind.is_number() {
			'<th class="number">${name}${menu}</th>'
		} else {
			'<th>${name}${menu}</th>'
		}
	}
	// What has a name has the link to edit it first, as an ID is.
	if named {
		head = '<th></th>' + head
	}
	mut rows := []string{}
	for row in 0 .. result.rows.len {
		mut cells := ''
		for i in 0 .. result.columns.len {
			cells += t.cell(kind, view, query, result, row, i, here)
		}
		if named {
			key := result.rows[row][result.index(kind.key)].text
			cells = '<td class="find"><a href="${esc(edit_address(kind, key, here))}" title="Change the ${esc(kind.one)}" aria-label="Edit">✏️</a></td>' + cells
		}
		rows << '<tr>${cells}</tr>'
	}
	// The fields are from the fields table, as they are for the command. Each
	// that the query has is ticked, and the others can be added to it.
	fields := registry.map('<tr><td class="in">${if it.column_name in result.columns {
		'<span title="In the query">✓</span>'
	} else if address := columns_address(ColumnChange{ add: it.column_name }) {
		'<a class="add" href="${esc(address)}" title="Add ${esc(it.column_name)} to the query">+</a>'
	} else {
		''
	}}</td><td><code>${esc(it.column_name)}</code></td><td>${esc(it.type_name)}</td><td>${if it.cli_name == '' {
		''
	} else {
		'<code>${esc(it.cli_name)}</code>'
	}}</td><td>${esc(it.id3_tag)}</td><td>${esc(it.description)}</td></tr>').join('\n')

	// The query and a toolbar under it, in one box. The fields open over the
	// rows, like the menu of a tab.
	return t.shell(view.name, view.id, '<form class="query" method="get" action="${view.path()}">
<div class="editor">
<div class="code">
<pre id="shown" aria-hidden="true"></pre>
<textarea name="q" id="query" rows="3" placeholder="${esc(where_condition(kind.example))}" autofocus autocomplete="off" autocapitalize="off" spellcheck="false">${esc(query)}</textarea>
</div>
<div class="toolbar">
<button type="submit" name="run" value="1" title="Runs the query and keeps it for the tab (Ctrl+Enter or ⌘+Enter in the query)">Run</button>
<a class="button plain" href="${esc(bulk_edit_address(kind, query, here))}" title="Set fields of all of the ${kind.name} that the query lists">Bulk edit ${of_count(kind,
		listed)}…</a>
${if kind.name == 'mixes' {
		'<a class="button plain" href="${esc(organize_address(query, here))}" title="Move the files of the mixes that the query lists to where they go in the root directory">Organize ${of_count(kind,
			listed)}…</a>'
	} else {
		''
	}}
${reset}
<span class="spacer"></span>
${count}
<details class="menu fields">
<summary title="The fields that a query of ${kind.name} can use">Fields</summary>
<div>
<p>The query is SQL that is run on the database as it is. These are the fields of <code>${kind.name}</code> from the <code>fields</code> table, which <code>turnip ${kind.name} -help</code> also shows:</p>
<table class="help">
<tr><th></th><th>Field</th><th>Type</th><th>Set</th><th>ID3</th><th>Description</th></tr>
${fields}
</table>
<p>A query that starts with <code>SELECT</code> (or <code>WITH</code>) is run as it is. Anything else is an expression, such as <code>${esc(where_condition(kind.example))}</code>, which is the condition of the default query of ${kind.name} (see <a href="/settings">Settings</a>), so that only the rows it is true of are listed. Nothing is the default query.</p>
<p>For example: <code>${esc(kind.example)}</code></p>
</div>
</details>
<a class="functions" href="https://vsql.readthedocs.io/en/latest/functions-index.html" target="_blank" rel="noopener" title="The functions that a query can use">SQL functions ↗</a>
</div>
</div>
</form>
${shown_problem}',
		'<table class="rows">
<thead>
<tr>${head}</tr>
</thead>
<tbody>
${rows.join('\n')}
</tbody>
</table>')
}

// unknown_html is the "ID" of an artist, a title or a version that isn't known,
// which has the same color for all of them.
const unknown_html = '<i class="of-unknown">${unknown_name}</i>'

// version_html is a version, with the "ID" of one that isn't known in italics.
fn version_html(version string) string {
	rest := unknown_version(version) or { return esc(version) }

	return '${unknown_html}${esc(rest)}'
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
	--hover: #eadcf3;
	--problem: #c62828;
	/* What each thing is, wherever it is shown (see entity_class). */
	--artist: #a8365c;
	--version: #2f6f8f;
	--label: #1e6b2c;
	--genre: #646b12;
	--grouping: #7b5a3a;
	--mix: #0f7468;
	--track: #3d50b0;
	--comment: #c2620a;
	--unknown: #6f6a62;
	--love: #c62828;
	--invalid: rgba(229, 57, 53, 0.22);
	--found: rgba(255, 200, 0, 0.45);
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
		--hover: #352a42;
		--problem: #ef5350;
		--artist: #ec9fb4;
		--version: #7fb2cc;
		--label: #4f9a5c;
		--genre: #b9bf6b;
		--grouping: #c9ab8a;
		--mix: #4fd1bd;
		--track: #93a5f8;
		--comment: #f0954a;
		--unknown: #9a958c;
		--love: #ef5350;
		--invalid: rgba(229, 57, 53, 0.35);
		--found: rgba(255, 200, 0, 0.32);
	}
}
* { box-sizing: border-box; }
body {
	margin: 0;
	background: var(--bg);
	color: var(--fg);
	font: 14px/1.45 system-ui, -apple-system, "Segoe UI", sans-serif;
}
a { color: var(--accent); }
/* The types, as their titles are the color of the text. */
.of-mix { --of: var(--mix); color: var(--of); }
.of-track { --of: var(--track); color: var(--of); }
.of-artist { --of: var(--artist); color: var(--of); }
.of-version { --of: var(--version); color: var(--of); }
.of-label { --of: var(--label); color: var(--of); }
.of-genre { --of: var(--genre); color: var(--of); }
.of-grouping { --of: var(--grouping); color: var(--of); }
/* An "ID", whatever it is of. */
.of-unknown { color: var(--unknown); }
.of-comment { --of: var(--comment); color: var(--of); }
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
nav a.settings { margin-left: auto; }
/* The search box, before the tabs so that it is always in the first row of
   them, with what it found under it. */
.search { position: relative; margin-right: 12px; padding: 4px 0 6px; }
.search input { width: 200px; padding: 4px 8px; font: inherit; color: var(--fg); background: var(--field); border: 1px solid var(--line); border-radius: 6px; }
#matches {
	position: absolute;
	top: 100%;
	left: 0;
	z-index: 11;
	width: min(640px, calc(100vw - 160px));
	padding: 4px;
	background: var(--field);
	border: 1px solid var(--line);
	border-radius: 6px;
	box-shadow: 0 6px 18px rgba(0, 0, 0, 0.18);
}
#matches[hidden] { display: none; }
#matches.old a { opacity: 0.5; }
#matches p { margin: 0; padding: 6px 10px; color: var(--muted); }
nav #matches a { display: block; margin: 0; padding: 6px 10px; border: 0; border-radius: 4px; color: var(--fg); white-space: normal; overflow-wrap: anywhere; }
nav #matches a:hover, nav #matches a:focus-visible { background: var(--stripe); }
nav #matches a .of-artist { color: var(--of); }
#matches mark { color: inherit; background: var(--found); border-radius: 2px; }
nav a[class^="of-"], nav a[class^="of-"]:hover, nav .current > a[class^="of-"] { color: var(--of); }
nav a[class^="of-"] span { color: var(--muted); }
/* On the page that changes fields, the fields are beside the tracklist, over
   what saves them. All of each is shown, so only the page scrolls. */
body:has(.editing) header { padding-bottom: 0; }
body:has(.editing) nav { margin-bottom: 0; border-bottom: 0; }
main:has(.editing) { padding: 0; overflow: visible; }
.edit.editing { margin: 0; padding-top: 10px; }
.edit.editing .top { position: relative; display: flex; flex-wrap: wrap; align-items: center; gap: 8px 10px; margin: 0 24px 10px; }
.edit.editing .top h2 { flex: 1 1 260px; min-width: 0; margin: 0; overflow-wrap: anywhere; }
.edit.editing .tracklists { flex: none; display: flex; align-items: center; gap: 4px; }
.edit.editing .top > button, .edit.editing .tracklists a.button { flex: none; padding: 4px 12px; font-size: 13px; white-space: nowrap; }
.edit.editing .info > summary { padding: 4px 6px; cursor: pointer; }
.edit.editing .info { position: static; }
.edit.editing .info > div { left: auto; right: 0; margin-top: 4px; box-sizing: border-box; width: min(520px, calc(100vw - 48px)); padding: 4px 16px; font-size: 13px; line-height: 1.6; }
.edit.editing .info p { margin: 8px 0; }
.edit.editing > .problem, .edit.editing > .command { margin: 6px 24px 10px; }
.edit.editing > .command .status { margin: 0; }
.edit.editing > .command pre { margin: 6px 0 10px; }
.edit.editing form#edit { gap: 0; margin: 0; }
.edit.editing .panes { padding: 0 24px 12px; border-top: 1px solid var(--line); }
.edit.editing .panes.split { display: grid; grid-template-columns: minmax(360px, 460px) minmax(0, 1fr); gap: 20px; }
.edit.editing fieldset { position: relative; gap: 6px; padding: 4px 0 8px; border: 0; border-radius: 0; min-width: 0; }
.edit.editing legend { padding: 0; font-size: 12px; text-transform: uppercase; letter-spacing: 0.04em; color: var(--muted); }
.edit.editing .fields fieldset { margin-top: 6px; }
.edit.editing .title .info > summary { padding: 0; }
.edit.editing details.help > summary { position: absolute; top: 0; right: 0; padding: 0 4px; list-style: none; color: var(--muted); cursor: pointer; }
.edit.editing details.help > summary::-webkit-details-marker { display: none; }
.edit.editing details.help > summary:hover { color: var(--fg); }
.edit.editing details.details { margin-top: 14px; font-size: 13px; }
.edit.editing details.details > summary { color: var(--muted); cursor: pointer; }
.edit.editing .field { align-items: flex-start; }
.edit.editing .field label, .edit.editing .field .label { width: 116px; padding-top: 6px; }
.edit.editing .field .tag { font-size: 12px; color: var(--muted); opacity: 0.75; cursor: help; }
.edit.editing .field .label { padding-top: 0; color: var(--muted); }
.edit.editing .pair { display: flex; align-items: flex-start; gap: 8px; }
.edit.editing .pair .field { flex: 1 1 0; min-width: 0; }
.edit.editing .pair .field:first-child { flex: 1 1 128px; }
.edit.editing .pair .field + .slash { padding-top: 6px; color: var(--muted); }
.edit.editing .pair .slash + .field { gap: 4px; }
.edit.editing .pair .slash + .field label { width: auto; }
.edit.editing .field .to { position: relative; padding-right: 24px; flex: 1; min-width: 0; display: flex; flex-direction: column; align-items: stretch; gap: 3px; }
.edit.editing .field .to input[type=text], .edit.editing .field .to textarea { flex: none; box-sizing: border-box; width: 100%; padding: 5px 8px; }
.edit.editing .field .to select { align-self: flex-start; padding: 5px 8px; }
.edit.editing .field .to textarea { resize: vertical; field-sizing: content; min-height: 62px; }
.edit.editing .field .now { width: auto; font-size: 13px; }
/* The value that a changed field had is over what is under its icon. */
.edit.editing .was { position: absolute; top: 7px; right: 0; height: 16px; color: #d4a017; cursor: help; visibility: hidden; }
.edit.editing .differs .was { visibility: visible; }
.edit.editing .was .now {
	display: none;
	position: absolute;
	top: 100%;
	right: 0;
	z-index: 10;
	box-sizing: border-box;
	width: max-content;
	max-width: 280px;
	max-height: 240px;
	margin-top: 4px;
	padding: 6px 10px;
	overflow: auto;
	white-space: pre-wrap;
	color: var(--fg);
	background: var(--field);
	border: 1px solid var(--line);
	border-radius: 6px;
	box-shadow: 0 6px 18px rgba(0, 0, 0, 0.18);
}
.edit.editing .was:hover .now, .edit.editing .was:focus .now { display: block; }
/* The cover now and the one it would be set to are each half of the width of
   the elements of the other fields. The second, what sets it and which is which are only seen while it is checked. */
.edit.editing .covers { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; max-width: 460px; }
.edit.editing .covers figure { margin: 0; min-width: 0; }
.edit.editing .covers .art { display: flex; align-items: center; justify-content: center; box-sizing: border-box; aspect-ratio: 1; padding: 0; overflow: hidden; text-align: center; font-size: 12px; color: var(--muted); background: var(--field); border: 1px solid var(--line); border-radius: 6px; }
.edit.editing .covers .art img { width: 100%; height: 100%; object-fit: contain; }
.edit.editing .covers .art span { padding: 0 8px; }
.edit.editing .covers .problem { color: var(--problem); }
.edit.editing .covers [hidden] { display: none; }
.edit.editing .covers figcaption { padding-top: 4px; font-size: 13px; font-weight: 600; text-align: center; color: var(--muted); }
.edit.editing .cover-new .art { border: 2px dashed #d4a017; }
.edit.editing .cover-new .art:has(img:not([hidden])) { border-style: solid; }
.edit.editing .covers .cover-new figcaption { color: #d4a017; }
/* Until then the cover is larger, to fill the space that they have. */
.edit.editing .cover-field:not(:has([data-field]:checked)) figure:first-child .art { position: absolute; top: 0; left: 0; height: 100%; }
.edit.editing .cover-field:not(:has([data-field]:checked)) :is(input[type=text], .cover-new, figcaption) { visibility: hidden; }
.edit.editing .split > fieldset { display: flex; flex-direction: column; margin-top: 6px; }
.edit.editing .field.tracklist { flex: 1; flex-direction: column; align-items: stretch; gap: 6px; }
.edit.editing .tracklist .title { position: relative; display: flex; align-items: baseline; gap: 12px; }
.edit.editing .tracklist .title label { width: auto; padding: 0; }
.edit.editing .tracklist .hint { margin-left: auto; font-size: 12px; color: var(--muted); }
.edit.editing .tracklist .now { display: inline; }
/* The text in color is as tall as its lines, which makes the textarea over it
   as tall. The space under it is for a scrollbar of long lines. */
.edit.editing .lines-edit { flex: 1 0 auto; min-height: 140px; position: relative; overflow: hidden; background: var(--field); border-radius: 6px; }
.edit.editing .lines-edit textarea, .edit.editing .lines-edit pre, .edit.editing .changes .list {
	margin: 0;
	font: 12px/18px ui-monospace, Menlo, monospace;
	letter-spacing: normal;
	tab-size: 8;
	white-space: pre;
	overflow-wrap: normal;
}
.edit.editing .lines-edit textarea { position: absolute; inset: 0; box-sizing: border-box; width: 100%; height: 100%; padding: 8px 10px; resize: none; overflow: auto hidden; color: transparent; caret-color: var(--fg); background: transparent; opacity: 1; }
.edit.editing .lines-edit textarea::selection { color: transparent; background: rgba(120, 140, 255, 0.35); }
.edit.editing .lines-edit .backdrop { overflow: hidden; pointer-events: none; }
.edit.editing .lines-edit .backdrop pre { box-sizing: border-box; width: max-content; min-width: 100%; padding: 9px 11px 25px; color: var(--fg); }
/* What is highlighted keeps the color of what it is, a bit nearer to that of
   the text, so that it can be read on the highlight. */
.edit.editing mark { color: color-mix(in srgb, currentColor 75%, var(--fg)); background: rgba(212, 160, 23, 0.16); box-shadow: inset 0 -2px #d4a017; border-radius: 2px 2px 0 0; }
.edit.editing .tk-estimated, .edit.editing .tk-number { color: var(--muted); }
.edit.editing .tk-artist { color: var(--artist); }
.edit.editing .tk-version { color: var(--version); }
.edit.editing .tk-label { color: var(--label); }
.edit.editing .tk-unknown { font-style: italic; color: var(--unknown); }
.edit.editing .tk-comment { color: var(--comment); }
.edit.editing .tk-love { color: var(--love); }
/* A line that can not be read is red to the end of the editor, even where it
   differs. */
.edit.editing .tk-invalid { display: inline-block; min-width: 100%; vertical-align: top; background: var(--invalid); }
.edit.editing .tk-invalid mark { background: none; box-shadow: none; }
.edit.editing .changes { flex: none; display: flex; flex-direction: column; gap: 4px; }
.edit.editing .changes[hidden] { display: none; }
.edit.editing .changes .title label { margin-left: auto; font-size: 13px; }
.edit.editing .changes .about { font-weight: 600; }
.edit.editing .changes .list { overflow-x: auto; padding: 4px 0; background: var(--field); border: 1px solid var(--line); border-radius: 6px; }
.edit.editing .changes .row { display: flex; width: max-content; min-width: 100%; box-sizing: border-box; padding: 0 10px; }
.edit.editing .changes .row[data-line] { cursor: pointer; }
.edit.editing .changes .row:hover { background: var(--stripe); }
.edit.editing .changes .at { flex: none; width: 28px; color: var(--muted); }
.edit.editing .changes .at:nth-child(3) { width: 62px; }
.edit.editing .changes .row.is-same .text { opacity: 0.6; }
.edit.editing .changes .row.is-removed .text { text-decoration: line-through; }
.edit.editing .changes .row.is-now + .row.is-was { margin-top: 4px; }
.edit.editing .bar { flex: none; display: flex; align-items: flex-end; gap: 24px; padding: 8px 24px 10px; border-top: 1px solid var(--line); }
.edit.editing .bar fieldset { flex: 1; padding: 0; gap: 4px; }
.edit.editing .bar legend { display: none; }
.edit.editing .bar pre.paths { margin: 0; padding: 4px 8px; font-size: 12px; }
.edit.editing .bar .buttons { flex: none; align-items: center; margin: 0 0 0 auto; }
.edit.editing .bar .buttons .status { margin: 0 4px 0 0; white-space: nowrap; color: var(--muted); }
@media (max-width: 1100px) {
	.edit.editing .panes.split { display: block; }
	.edit.editing .split > fieldset { margin-top: 24px; }
	.edit.editing .bar { flex-direction: column; align-items: stretch; gap: 6px; }
}
/* The bookmark for the bookmarks bar, at the right of the tabs. */
.edit .tracklists ol { margin: 8px 0; padding-left: 22px; font-size: 13px; line-height: 1.7; }
.edit a.bookmarklet { display: inline-block; padding: 1px 8px; border: 1px solid var(--accent); border-radius: 4px; cursor: grab; text-decoration: none; font-weight: 600; }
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
	box-shadow: inset 0 2px 0 var(--of);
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
details.menu form.filter { padding: 4px 8px; }
details.menu form.filter input { width: 100%; box-sizing: border-box; font: inherit; }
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
details.menu .item[class*="of-"] { color: var(--of); }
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
form { display: flex; gap: 8px; align-items: flex-start; }
/* The query of a view. What is typed is in the textarea, which has no color of
   its own: the same text is shown behind it with the words of SQL in color. */
.editor {
	position: relative;
	flex: 1;
	min-width: 0;
	background: var(--field);
	border: 1px solid var(--line);
	border-radius: 6px;
}
.editor:focus-within { border-color: var(--accent); }
form.query { display: block; }
.editor pre, .editor textarea {
	margin: 0;
	padding: 8px 10px;
	font: 14px/1.45 ui-monospace, "SF Mono", Menlo, Consolas, monospace;
	white-space: pre-wrap;
	overflow-wrap: anywhere;
	tab-size: 4;
}
.editor .code { position: relative; }
.editor pre { position: absolute; inset: 0; overflow: hidden; pointer-events: none; color: var(--fg); }
.editor pre b { font-weight: inherit; color: var(--accent); }
.editor textarea {
	display: block;
	position: relative;
	width: 100%;
	color: transparent;
	caret-color: var(--fg);
	background: transparent;
	border: 0;
	outline: 0;
	resize: none;
	overflow: hidden;
}
/* Past 5 lines it scrolls, and what is shown under it scrolls with it. The
   room for a scroll bar is kept in both, so that their lines wrap the same. */
.editor textarea.scrolls { overflow-y: auto; }
.editor .code:has(textarea.scrolls) pre, .editor textarea.scrolls { scrollbar-gutter: stable; }
.editor textarea::placeholder { color: var(--muted); }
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
button.danger { background: var(--problem); }
table.preview { border-collapse: collapse; font-size: 13px; margin: 8px 0; }
table.preview th, table.preview td { text-align: left; padding: 3px 12px 3px 0; vertical-align: top; }
table.preview th { color: var(--muted); font-weight: normal; }
button.plain {
	padding: 7px 14px;
	color: var(--fg);
	background: transparent;
	border: 1px solid var(--line);
}
button.plain:hover, a.button.plain:hover { border-color: var(--muted); }
a.button.plain {
	display: inline-block;
	padding: 7px 14px;
	color: var(--fg);
	text-decoration: none;
	border: 1px solid var(--line);
	border-radius: 6px;
}
/* Under the query, in the same box: what is done with it on the left, and what
   helps to write it on the right. */
.toolbar {
	display: flex;
	align-items: center;
	gap: 6px;
	padding: 4px 6px;
	font-size: 13px;
	border-top: 1px solid var(--line);
	border-radius: 0 0 6px 6px;
	background: var(--stripe);
}
.toolbar button, .toolbar a.button.plain { padding: 3px 12px; font-size: 13px; }
.toolbar button.plain, .toolbar a.button.plain { padding: 2px 11px; background: var(--field); }
.toolbar a.clear { margin-left: 4px; }
.toolbar .spacer { flex: 1; }
.toolbar .status { margin: 0 6px; }
.toolbar a.functions, .toolbar details.menu summary { padding: 3px 6px; color: var(--muted); text-decoration: none; }
.toolbar a.functions:hover, .toolbar details.menu summary:hover { color: var(--fg); }
details.menu.fields > div {
	top: calc(100% + 6px);
	width: max-content;
	max-width: min(960px, calc(100vw - 48px));
	max-height: 70vh;
	overflow: auto;
	padding: 4px 14px;
	font-size: 13px;
	color: var(--muted);
}
details.menu.fields[open] summary { color: var(--fg); }
details { margin-top: 8px; color: var(--muted); font-size: 13px; }
/* The fields of a view scroll with its rows. */
main > details { margin: 8px 24px; }
summary { cursor: pointer; width: fit-content; }
table.help { margin: 8px 0; border-collapse: collapse; }
table.help td, table.help th { padding: 2px 16px 2px 0; vertical-align: top; text-align: left; }
table.help th { font-size: 12px; font-weight: 600; text-transform: uppercase; letter-spacing: 0.04em; color: var(--muted); }
table.help td code { white-space: nowrap; }
details p { margin: 8px 0; }
code {
	font: 12.5px ui-monospace, "SF Mono", Menlo, Consolas, monospace;
	color: var(--fg);
}
main { padding: 8px 0 32px; overflow-x: auto; }
.status { color: var(--muted); margin: 8px 24px; }
.progress { margin: 24px 24px 8px; max-width: 480px; }
.progress progress { width: 100%; height: 8px; accent-color: var(--accent); }
.progress .status { margin: 8px 0; }
.problem { color: var(--problem); margin: 8px 24px; }
header .problem { margin: 8px 2px 0; }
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
/* The row under the pointer, to follow it across a wide table. */
table.rows tbody tr:hover { background: var(--hover); }
table.rows td { border-bottom: 1px solid var(--line); }
table.rows .number { text-align: right; font-variant-numeric: tabular-nums; }
table.rows td.title { font-weight: 550; }
table.rows td.number, table.rows td.detail { color: var(--muted); }
table.rows td.find { width: 1px; }
/* One address per line. */
table.rows td.urls { padding-top: 4px; padding-bottom: 4px; font-size: 13px; line-height: 1.5; }
table.rows td.urls a { color: var(--accent); text-decoration: underline; }
table.rows td.find a { font-size: 13px; margin: 0 4px; text-decoration: none; }
table.rows a.jump { font-size: 11px; color: var(--muted); margin-left: 4px; white-space: nowrap; text-decoration: none; }
table.rows a.jump:hover { color: var(--fg); }
table.rows th details.menu.column { display: inline-block; vertical-align: middle; font-weight: 400; text-transform: none; letter-spacing: 0; text-align: left; }
table.rows th details.menu.column summary { padding: 0 4px; cursor: pointer; }
details.menu a.item { text-decoration: none; }
details.menu a.item:hover { background: var(--stripe); }
table.help td.in { padding-right: 8px; text-align: center; color: var(--muted); }
table.help td.in a.add { text-decoration: none; font-weight: 600; }
/* The page that changes a mix. */
.edit { margin: 16px 24px; }
.edit h2 { margin: 0 0 12px; font-size: 18px; }
.edit .status, .edit .problem { margin: 8px 0; }
.edit .warning {
	padding: 8px 12px;
	font-weight: 600;
	border: 1px solid var(--problem);
	border-radius: 6px;
}
.edit .warning code { color: inherit; }
/* The command that saving runs is only shown when it is opened. */
details.command > summary { cursor: pointer; }
details.command > summary:hover { color: var(--fg); }
details.command > pre.command { margin-left: 24px; margin-right: 24px; }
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
.edit legend { padding: 0 6px; font-weight: 600; }
.edit fieldset .status { margin: 0 0 4px; font-size: 13px; }
.edit fieldset code { word-break: break-all; }
.edit .field { display: flex; align-items: center; gap: 12px; }
.edit .field label, .edit .field .label { width: 110px; flex: none; }
.edit .field .value { flex: 1; overflow-wrap: anywhere; }
.edit .field .now { width: 32%; flex: none; color: var(--muted); overflow-wrap: anywhere; }
.edit .field.head { font-size: 12px; font-weight: 600; text-transform: uppercase; letter-spacing: 0.04em; color: var(--muted); }
.edit .field.head .to { flex: 1; }
.edit .field input[type=text], .edit .field select, .edit .field textarea {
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
.edit .field .to[class*="of-"] :is(input[type=text], textarea) { color: var(--of); }
.edit .field input.changed, .edit .field select.changed, .edit .field textarea.changed { border-color: #d4a017; box-shadow: 0 0 0 1px #d4a017; }
.edit fieldset.organize { min-width: 0; }
.edit pre.paths { max-width: 100%; margin: 4px 0 0; padding: 10px 12px; font: 13px ui-monospace, "SF Mono", Menlo, Consolas, monospace; white-space: pre; overflow-x: auto; background: var(--field); border: 1px solid var(--line); border-radius: 6px; }
.edit pre.paths.differs { border-color: #d4a017; box-shadow: 0 0 0 1px #d4a017; }
.edit pre.paths .diff { background: #d4a017; color: #000; }
.edit .buttons { display: flex; gap: 8px; margin-top: 8px; }
.edit .buttons .remove { margin-left: auto; }
.settings .field.off input[type=text] { opacity: 0.5; }
.settings details.variables { margin-top: 8px; font-size: 13px; }
.settings details.variables summary { cursor: pointer; color: var(--muted); }
.settings details.variables td { padding: 3px 12px 3px 0; vertical-align: top; }
.settings details.variables td.name { white-space: nowrap; }
.settings details.variables td.example { min-width: 12em; }
.settings details.variables td.example code { word-break: normal; overflow-wrap: break-word; }
button:disabled { opacity: 0.5; cursor: default; }
form.search { margin: 8px 24px; flex-direction: column; align-items: flex-start; }
form.search .status { margin: 8px 0; }
/* A cover has no space around it: it is against the left of the window and the
   rows above and below. */
table.rows td.cover { width: 40px; padding: 0; line-height: 0; border-bottom: 0; }
table.rows td.cover + td { padding-left: 12px; }
table.rows td.loved { width: 1px; padding-right: 8px; }
/* The heart that sets love. One that is not loved is faint until its row is
   pointed at. */
table.rows td.loved form { display: block; }
button.heart, button.tick { padding: 0 2px; font-size: 16px; line-height: 1; color: var(--muted); background: transparent; opacity: 0.45; }
button.tick { white-space: nowrap; }
button.heart.on, button.tick.on { opacity: 1; }
div.listens { position: fixed; z-index: 20; min-width: 170px; padding: 4px; font-size: 14px; background: var(--field); border: 1px solid var(--line); border-radius: 6px; box-shadow: 0 6px 18px rgba(0, 0, 0, 0.18); }
div.listens .item { display: block; width: 100%; padding: 6px 10px; font: inherit; text-align: left; white-space: nowrap; color: var(--fg); background: transparent; border: 0; border-radius: 4px; }
div.listens .item:hover, div.listens .item:focus-visible { background: var(--stripe); }
div.listens form { display: flex; gap: 6px; padding: 4px 10px; }
div.listens input { font: inherit; }
tr:hover button.heart, tr:hover button.tick { opacity: 0.8; }
tr:hover button.heart.on, tr:hover button.tick.on { opacity: 1; }
button.tick:hover { color: var(--accent); opacity: 1; }
button.heart:hover { color: var(--problem); opacity: 1; }
button.heart:not(.on), button.tick:not(.on) { filter: grayscale(1); opacity: 0.2; }
button.tick:not(.on) { opacity: 0.45; }
tr:hover button.heart:not(.on), tr:hover button.tick:not(.on) { opacity: 0.45; }
button.heart:not(.on):hover, button.tick:not(.on):hover { filter: none; opacity: 0.6; }
table.rows td.cover img { display: block; object-fit: cover; background: var(--stripe); }
table.rows td a { color: inherit; text-decoration: none; }
table.rows td a:hover { text-decoration: underline; }
table.rows td.find a:hover { text-decoration: none; }
'

// named_column is the field of a kind that names one of its rows, such as the
// artist of a track, which a mix has from its file.
fn named_column(kind Kind, short string) string {
	return if kind.name == 'mixes' { file_prefix + short } else { kind.column(short) }
}
