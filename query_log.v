module main

import elliotchance.vsql.vsql
import os
import time

// verbose_env is set (by -v, see take_verbose_arg) when every statement that is
// run on a database is printed with how long it took (see log_statement). It's
// in the environment so that the commands that the app runs (see run_turnip)
// print theirs too.
const verbose_env = 'TURNIP_VERBOSE'

// statement_log_prefix starts each line that log_statement prints, which is how
// run_turnip tells them apart from what the command printed.
const statement_log_prefix = '[sql '

// take_verbose_arg removes -v (or --verbose) from the arguments, wherever it
// is, and turns on the printing of statements if it was there.
fn take_verbose_arg(args []string) []string {
	rest := args.filter(it !in ['-v', '--verbose'])
	if rest.len != args.len {
		os.setenv(verbose_env, '1', true)
	}

	return rest
}

fn is_verbose() bool {
	return os.getenv(verbose_env) != ''
}

// Db is a database connection, which prints each statement with -v (see
// log_statement).
@[heap]
struct Db {
mut:
	conn &vsql.Connection
}

// open_vsql opens a database file (or :memory:) without checking that it's one
// of turnip, see open_db.
fn open_vsql(path string) !&Db {
	return &Db{
		conn: vsql.open(path)!
	}
}

fn (mut db Db) query(stmt string) !vsql.Result {
	sw := time.new_stopwatch()
	result := db.conn.query(stmt) or {
		log_statement(stmt, {}, sw.elapsed(), vsql.Result{}, err.msg())
		return err
	}
	log_statement(stmt, {}, sw.elapsed(), result, '')

	return result
}

fn (mut db Db) prepare(stmt string) !Stmt {
	return Stmt{
		text:     stmt
		prepared: db.conn.prepare(stmt)!
	}
}

fn (mut db Db) close() {
	db.conn.close()
}

// Stmt is a prepared statement (see Db.prepare).
struct Stmt {
	text string
mut:
	prepared vsql.PreparedStmt
}

fn (mut s Stmt) query(params map[string]vsql.Value) !vsql.Result {
	sw := time.new_stopwatch()
	result := s.prepared.query(params) or {
		log_statement(s.text, params, sw.elapsed(), vsql.Result{}, err.msg())
		return err
	}
	log_statement(s.text, params, sw.elapsed(), result, '')

	return result
}

// min_logged_time is the least time, without its wait for the disk, that a
// statement must take for log_statement to print it. The others are fast
// enough not to matter, so leaving them out leaves the ones worth optimizing.
const min_logged_time = 10 * time.millisecond

// log_statement prints (to stderr, with -v) a statement that was run on one
// line, with how long it took and what that time was spent on (see
// format_elapsed), its parameters and its error (if it had one). A statement
// that took less than min_logged_time (not counting its disk wait) and did not
// fail is not printed.
fn log_statement(stmt string, params map[string]vsql.Value, elapsed time.Duration, result vsql.Result, error_msg string) {
	if !is_verbose() {
		return
	}
	if error_msg == '' && elapsed - result.elapsed_io < min_logged_time {
		return
	}
	mut line := '${statement_log_prefix}${format_elapsed(elapsed, result)}] ${stmt.fields().join(' ')}'
	if params.len > 0 {
		mut keys := params.keys()
		keys.sort()
		values := keys.map('${it}=${short_value(params[it] or { vsql.new_null_value(.is_varchar) })}')
		line += ' -- ${values.join(', ')}'
	}
	if error_msg != '' {
		line += ' -- error: ${error_msg}'
	}
	eprintln(line)
}

// format_elapsed is how long a statement took, in seconds, and the parts of
// that time of at least 1ms: parsing it, waiting for locks, waiting for the
// disk and SLEEP. The rest of the time is the execution, so the parts add up to
// the whole time, such as "1.034s = 0.2s exec + 0.8s disk + 0.034s lock".
fn format_elapsed(elapsed time.Duration, result vsql.Result) string {
	parts := {
		'parse': result.elapsed_parse
		'lock':  result.elapsed_lock
		'disk':  result.elapsed_io
		'sleep': result.elapsed_sleep
	}
	mut shown := []string{}
	mut exec := elapsed
	for name, part in parts {
		if part >= time.millisecond {
			shown << '${format_seconds(part)} ${name}'
			exec -= part
		}
	}
	if shown.len == 0 {
		return format_seconds(elapsed)
	}

	return '${format_seconds(elapsed)} = ${format_seconds(exec)} exec + ${shown.join(' + ')}'
}

fn format_seconds(d time.Duration) string {
	return '${d.seconds():.3f}s'
}

// short_value is a parameter as it's printed by log_statement, which is cut
// short (such as for the image of a cover).
fn short_value(value vsql.Value) string {
	text := value.str().fields().join(' ')
	if text.len > 60 {
		return '${text[..57]}...'
	}

	return text
}

// file_log_prefix starts each line that log_file prints.
const file_log_prefix = '[file '

// log_file prints (to stderr, with -v) a file that was written (what is
// written, such as "cue", and its path), with how long writing it took.
fn log_file(what string, path string, elapsed time.Duration) {
	if is_verbose() {
		eprintln('${file_log_prefix}${format_seconds(elapsed)}] ${what} ${path}')
	}
}

// write_logged_file writes a text file (see log_file).
fn write_logged_file(what string, path string, text string) ! {
	sw := time.new_stopwatch()
	os.write_file(path, text)!
	log_file(what, path, sw.elapsed())
}

// is_log_line is if a line that a command printed is one of -v (see
// log_statement and log_file).
fn is_log_line(line string) bool {
	return line.starts_with(statement_log_prefix) || line.starts_with(file_log_prefix)
}

// take_statement_logs removes the lines that log_statement (and log_file)
// printed from the output of a command that the app ran (see run_turnip), and prints them.
fn take_statement_logs(output string) string {
	if !output.contains(statement_log_prefix) && !output.contains(file_log_prefix) {
		return output
	}
	mut rest := []string{}
	for line in output.split_into_lines() {
		if is_log_line(line) {
			eprintln(line)
		} else {
			rest << line
		}
	}
	trailing := if output.ends_with('\n') { '\n' } else { '' }

	return rest.join('\n') + trailing
}
