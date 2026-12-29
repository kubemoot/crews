"""Tests for server.py. Run from the repository root:

    python3 -I -m unittest discover -s oguide-crew/search-server -p 'test_*.py'
"""
import contextlib
import datetime
import http.client
import io
import json
import os
import re
import socket
import tempfile
import threading
import unittest
import unittest.mock
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from typing import ClassVar

import server

TODAY = datetime.date(2026, 10, 20)
NOW = datetime.datetime(2026, 10, 20, 12, 0, tzinfo=datetime.UTC)
KEY = "sekret-key-value-123"


def book(title, date, **extra):
    item = {"title": title, "authors": ["A. Author"], "marketing_type": "book", "publication_date": date,
            "url": f"https://learning.oreilly.com/library/view/-/{title.replace(' ', '')}/", "page_count": 100}
    return {**item, **extra}


def event(title, sessions, published="2026-08-01"):
    return {"title": title, "authors": ["E. Teacher"], "marketing_type": "live course",
            "publication_date": published, "live_event_start_dates": sessions,
            "url": f"https://learning.oreilly.com/live-events/-/{title.replace(' ', '')}/"}


class FakeCatalog:
    """Answers each search with the next prepared list and records the arguments."""

    def __init__(self, *answers, error=None):
        self.answers, self.calls, self.error = list(answers), [], error

    def search(self, arguments):
        self.calls.append(arguments)
        if self.error:
            raise self.error
        return self.answers.pop(0) if self.answers else []


class FailingNthCatalog(FakeCatalog):
    """Like FakeCatalog, but the calls numbered in `failing` (from 1) raise a catalog error."""

    def __init__(self, failing, *answers):
        super().__init__(*answers)
        self.failing = failing

    def search(self, arguments):
        if len(self.calls) + 1 in self.failing:
            self.calls.append(arguments)
            self.answers.pop(0) if self.answers else None
            raise server.CatalogError("boom")
        return super().search(arguments)


class StatusTest(unittest.TestCase):
    def status(self, item):
        return server.status_of(item, TODAY)

    def test_published_today_is_released(self):
        self.assertEqual("Released", self.status(book("T", "2026-10-20")))

    def test_published_yesterday_is_released(self):
        self.assertEqual("Released", self.status(book("T", "2026-10-19")))

    def test_published_tomorrow_is_scheduled(self):
        self.assertEqual("Scheduled", self.status(book("T", "2026-10-21")))

    def test_a_timestamp_uses_its_date_part(self):
        self.assertEqual("Scheduled", self.status(book("T", "2026-10-21T00:00:00Z")))

    def test_an_item_without_a_date_is_released(self):
        self.assertEqual("Released", self.status(book("T", "")))

    def test_a_live_event_with_a_session_today_is_scheduled(self):
        self.assertEqual("Scheduled", self.status(event("E", ["2026-10-19", "2026-10-20"])))

    def test_a_live_event_whose_sessions_are_past_is_released(self):
        self.assertEqual("Released", self.status(event("E", ["2026-10-19"])))

    def test_the_label_ignores_the_publication_date_of_an_event(self):
        self.assertEqual("Scheduled", self.status(event("E", ["2026-12-01"], published="2026-01-01")))


class OrderingTest(unittest.TestCase):
    def test_released_newest_first_and_scheduled_soonest_first(self):
        items = [book("Old", "2020-01-01"), book("Next", "2027-02-25"), book("New", "2026-09-01"),
                 book("Soon", "2026-10-27"), event("Later", ["2026-12-11"]), event("Sooner", ["2026-10-22"])]
        released, scheduled = server.ordered(items, TODAY)
        self.assertEqual(["New", "Old"], [e["title"] for e in released])
        self.assertEqual(["Sooner", "Soon", "Later", "Next"], [e["title"] for e in scheduled])

    def test_an_event_sorts_by_its_next_session_not_a_past_one(self):
        items = [event("Two", ["2026-10-01", "2026-12-01"]), event("One", ["2026-11-01"])]
        _, scheduled = server.ordered(items, TODAY)
        self.assertEqual(["One", "Two"], [e["title"] for e in scheduled])

    def test_an_item_keeps_the_catalog_values_and_gets_a_status(self):
        shaped = server.shape(book("T", "2026-01-01", unknown_field="x"), TODAY)
        self.assertEqual({"title", "authors", "format", "publication_date", "page_count", "status", "url"},
                         set(shaped))
        self.assertEqual("book", shaped["format"])


class SearchArgumentsTest(unittest.TestCase):
    def test_find_released_filters_to_dates_up_to_today(self):
        catalog = FakeCatalog([book("A", "2026-01-01")])
        out = server.find_released(catalog, "vector databases", TODAY)
        call = catalog.calls[0]
        self.assertEqual("vector databases", call["query"])
        self.assertEqual(25, call["n_items"])
        self.assertNotIn("content_types", call)
        self.assertEqual("2026-10-20", call["date_range"]["end_date"])
        self.assertNotIn("start_date", call["date_range"])
        self.assertEqual(["A"], [e["title"] for e in out["released"]])

    def test_find_scheduled_filters_to_dates_from_today(self):
        catalog = FakeCatalog([book("B", "2027-01-01")])
        out = server.find_scheduled(catalog, "agents", TODAY)
        self.assertEqual("2026-10-20", catalog.calls[0]["date_range"]["start_date"])
        self.assertNotIn("end_date", catalog.calls[0]["date_range"])
        self.assertEqual("Scheduled", out["scheduled"][0]["status"])

    def test_scheduled_recorded_content_leaves_live_events_out(self):
        catalog = FakeCatalog([book("B", "2027-01-01"), event("Live", ["2026-12-01"])])
        out = server.find_scheduled(catalog, "agents", TODAY)
        self.assertEqual(["B"], [e["title"] for e in out["scheduled"]])

    def test_the_author_search_makes_five_calls(self):
        ford = ["Neal Ford"]
        catalog = FakeCatalog([book("Past", "2025-01-01", authors=ford)], [book("Future", "2027-02-25", authors=ford)])
        out = server.find_by_author(catalog, "Neal Ford", TODAY)
        past, future, other_past, other_future, _live = catalog.calls
        self.assertEqual(["Neal Ford"], past["author_filter"])
        self.assertEqual("*", past["query"])
        self.assertEqual("2026-10-20", past["date_range"]["end_date"])
        self.assertEqual("desc", past["sort_order"])
        self.assertEqual("2026-10-20", future["date_range"]["start_date"])
        self.assertEqual("asc", future["sort_order"])
        self.assertEqual(["Past"], [e["title"] for e in out["released_books"]])
        self.assertEqual(["Future"], [e["title"] for e in out["scheduled_books"]])
        self.assertEqual("desc", other_past["sort_order"])
        self.assertEqual("asc", other_future["sort_order"])

    def test_an_item_in_both_author_calls_appears_once(self):
        shared = {**event("Both", ["2026-12-01"]), "authors": ["Nina Nguyen"]}
        out = server.find_by_author(FakeCatalog([], [], [shared], [shared]), "Nina Nguyen", TODAY)
        self.assertEqual(1, len(out["released_other_formats"]) + len(out["scheduled_other_formats"]))

    def test_live_events_use_the_live_event_type_and_no_date_filter(self):
        catalog = FakeCatalog([event("E", ["2026-11-01"])])
        out = server.find_live_events(catalog, "agentic AI", TODAY)
        call = catalog.calls[0]
        self.assertEqual(["live-events"], call["content_types"])
        self.assertEqual("upcoming_events", call["order_by"])
        self.assertNotIn("date_range", call)
        self.assertEqual("Scheduled", out["scheduled"][0]["status"])

    def test_a_live_search_with_no_results_is_nothing_found_not_an_error(self):
        # The catalog answers an empty list, not an empty object, when it finds nothing.
        reply = json.dumps({"isError": False, "content": json.dumps({"search_results": []})})
        self.assertEqual([], server.items_from(reply))
        result = server.call_tool("find_live_events", {"topic": "watermarking"},
                                  server.GatewayCatalog("http://gw", opener=lambda *a, **k: io.BytesIO(reply.encode())),
                                  TODAY)
        self.assertFalse(result["isError"])
        self.assertIn("Nothing found", json.loads(result["content"][0]["text"])["message"])

    def test_items_from_reads_a_list_of_items(self):
        reply = json.dumps({"isError": False, "content": json.dumps({"search_results": [{"title": "T"}, "x"]})})
        self.assertEqual([{"title": "T"}], server.items_from(reply))

    def test_the_repeat_store_is_bounded_and_drops_the_oldest(self):
        clock = [1.0]
        recent = server.RecentCalls(lambda: clock[0], 20, max_entries=3)
        for n in range(5):
            clock[0] += 1
            recent.remember(("t", "find_released", f"q{n}"), {"n": n})
        self.assertEqual(3, len(recent._seen))
        self.assertIsNone(recent.earlier(("t", "find_released", "q0")))
        self.assertIsNone(recent.earlier(("t", "find_released", "q1")))
        self.assertEqual({"n": 4}, recent.earlier(("t", "find_released", "q4")))

    def test_remembering_prunes_expired_searches_and_refreshes_a_repeated_key(self):
        clock = [1.0]
        recent = server.RecentCalls(lambda: clock[0], 20, max_entries=3)
        recent.remember(("t", "a", "x"), {"n": 1})
        clock[0] = 30.0
        recent.remember(("t", "a", "y"), {"n": 2})
        self.assertEqual(1, len(recent._seen))
        recent.remember(("t", "a", "y"), {"n": 3})
        self.assertEqual({"n": 3}, recent.earlier(("t", "a", "y")))

    def test_items_from_refuses_a_result_that_is_neither_list_nor_object(self):
        reply = json.dumps({"isError": False, "content": json.dumps({"search_results": "none"})})
        with self.assertRaises(server.CatalogError):
            server.items_from(reply)

    def test_an_author_search_lists_their_live_events_with_no_date_filter(self):
        hopkins = "Bruce Hopkins"
        live = {**event("Series", ["2026-11-19T16:00:00Z", "2026-12-03T16:00:00Z"]), "authors": [hopkins],
                "publication_date": "2026-09-03"}
        catalog = FakeCatalog([], [], [], [], [live])
        out = server.find_by_author(catalog, hopkins, TODAY)
        self.assertEqual(["Series"], [e["title"] for e in out["upcoming_live_events"]])
        self.assertEqual(["2026-11-19T16:00:00Z", "2026-12-03T16:00:00Z"],
                         out["upcoming_live_events"][0]["live_event_start_dates"])
        call = catalog.calls[4]
        self.assertEqual(["live-events"], call["content_types"])
        self.assertEqual([hopkins], call["author_filter"])
        self.assertEqual("upcoming_events", call["order_by"])
        self.assertNotIn("date_range", call)
        for other in catalog.calls[:4]:
            self.assertNotIn("live-events", other["content_types"])

    def test_a_failed_live_search_is_named_and_the_rest_of_the_author_list_stays(self):
        catalog = FailingNthCatalog({5}, [book("B", "2026-01-01", authors=["Bruce Hopkins"])], [], [], [])
        out = server.find_by_author(catalog, "Bruce Hopkins", TODAY)
        self.assertEqual(1, len(out["released_books"]))
        self.assertIn("live events could not be searched", out["message"])

    def test_the_released_search_leaves_live_events_to_find_live_events(self):
        out = server.find_released(FakeCatalog([book("B", "2026-01-01"), event("E", ["2026-11-01"])]), "x", TODAY)
        self.assertEqual(["B"], [e["title"] for e in out["released"]])

    def test_a_live_event_topic_that_names_an_author_points_to_find_by_author(self):
        items = [{**event(f"E{i}", ["2026-11-01"]), "authors": ["Bruce Hopkins"]} for i in range(3)]
        out = server.find_live_events(FakeCatalog(items), "Bruce Hopkins", TODAY)
        self.assertIn("find_by_author", out["message"])

    def test_the_model_cannot_supply_dates_or_counts(self):
        catalog = FakeCatalog([])
        server.call_tool("find_released", {"topic": "x", "n_items": 3, "date_range": {"end_date": "2000-01-01"}},
                         catalog, TODAY)
        self.assertEqual(25, catalog.calls[0]["n_items"])
        self.assertEqual("2026-10-20", catalog.calls[0]["date_range"]["end_date"])


class AuthorTest(unittest.TestCase):
    def test_names_match_without_case_initials_accents_or_order(self):
        wanted = server.name_tokens("Neal Ford")
        for author in ("Neal Ford", "neal ford", "Neal E. Ford", "Ford, Neal", "NEAL  FORD Jr."):
            self.assertTrue(server.has_author({"authors": [author]}, wanted), author)
        self.assertTrue(server.has_author({"authors": ["Zoe M\u00fcller"]}, server.name_tokens("Zoe Muller")))

    def test_other_people_do_not_match(self):
        wanted = server.name_tokens("Neal Ford")
        for authors in (["Neil Ford"], ["Neal Fordham"], ["Henry Ford"], ["Mark Richards"], [], None):
            self.assertFalse(server.has_author({"authors": authors}, wanted), authors)

    def test_find_by_author_keeps_only_the_authors_items(self):
        mine = book("Mine", "2025-01-01", authors=["Mark Richards", "Neal E. Ford"])
        other = book("Other", "2025-02-01", authors=["Luca Mezzalira"])
        out = server.find_by_author(FakeCatalog([mine, other], [], [event("Soon", ["2026-12-01"])]), "Neal Ford", TODAY)
        self.assertEqual(["Mine"], [e["title"] for e in out["released_books"]])
        self.assertEqual([], out["scheduled_books"])
        self.assertEqual([], out["released_other_formats"])

    def test_every_book_is_returned_though_recent_events_and_videos_are_many(self):
        events = [event(f"Live {i}", [f"2026-11-{i + 1:02d}"], published="2026-09-01") for i in range(30)]
        events = [{**e, "authors": ["Sam Newman"]} for e in events]
        books = [book(f"Book {i}", f"201{i}-03-01", authors=["Sam Newman"]) for i in range(5)]
        catalog = FakeCatalog(books, [], events[:25], [])
        out = server.find_by_author(catalog, "Sam Newman", TODAY)
        self.assertEqual(5, len(out["released_books"]))
        self.assertEqual(25, len(out["scheduled_other_formats"]))
        self.assertEqual([["books"], ["books"]], [c["content_types"] for c in catalog.calls[:2]])
        self.assertNotIn("books", catalog.calls[2]["content_types"])
        self.assertEqual(server.N_BOOKS, catalog.calls[0]["n_items"])
        self.assertEqual(server.N_ITEMS, catalog.calls[2]["n_items"])

    def test_a_failed_search_loses_only_its_group(self):
        mine = [book("Old", "2020-01-01", authors=["Sam Newman"])]
        catalog = FailingNthCatalog({2}, mine, [], [], [])
        out = server.find_by_author(catalog, "Sam Newman", TODAY)
        self.assertEqual(["Old"], [e["title"] for e in out["released_books"]])
        self.assertIn("scheduled books could not be searched", out["message"])

    def test_the_tool_fails_only_when_every_search_fails(self):
        catalog = FakeCatalog(error=server.CatalogError("down"))
        with self.assertRaises(server.CatalogError) as raised:
            server.find_by_author(catalog, "Sam Newman", TODAY)
        self.assertEqual("every author search failed: down", str(raised.exception))

    def test_when_every_search_fails_the_error_says_why(self):
        catalog = FakeCatalog(error=server.CatalogError(f"{server.RECONNECT_ACCOUNT}: the gateway said: rejected"))
        with self.assertRaises(server.CatalogError) as raised:
            server.find_by_author(catalog, "Ken Kousen", TODAY)
        self.assertIn("your O'Reilly account needs reconnecting", str(raised.exception))
        self.assertEqual(1, str(raised.exception).count("rejected"))

    def test_a_refused_account_stays_the_no_access_error_when_every_search_fails(self):
        catalog = FakeCatalog(error=server.EntitlementError(server.NO_EXPERT_ACCESS))
        with self.assertRaises(server.EntitlementError):
            server.find_by_author(catalog, "Ken Kousen", TODAY)

    def test_a_group_at_its_limit_says_it_may_be_incomplete(self):
        books = [book(f"B{i}", "2020-01-01", authors=["Sam Newman"], url=f"u{i}") for i in range(server.N_BOOKS)]
        out = server.find_by_author(FakeCatalog(books, [], [], []), "Sam Newman", TODAY)
        self.assertEqual(server.N_BOOKS, len(out["released_books"]))
        self.assertIn("released books reached the limit of 50", out["message"])

    def test_below_the_limit_there_is_no_message(self):
        out = server.find_by_author(FakeCatalog([book("B", "2020-01-01", authors=["Sam Newman"])], [], [], []),
                                    "Sam Newman", TODAY)
        self.assertNotIn("message", out)

    def test_books_by_other_people_are_dropped_from_the_book_groups(self):
        mine = book("Mine", "2020-01-01", authors=["Sam Newman"])
        theirs = book("Theirs", "2020-01-01", authors=["Sam Newmann"])
        out = server.find_by_author(FakeCatalog([mine, theirs], [theirs], [], []), "Sam Newman", TODAY)
        self.assertEqual(["Mine"], [e["title"] for e in out["released_books"]])
        self.assertEqual([], out["scheduled_books"])

    def test_an_item_in_both_groups_is_listed_once_among_the_books(self):
        both = book("Both", "2020-01-01", authors=["Sam Newman"])
        out = server.find_by_author(FakeCatalog([both], [], [both], []), "Sam Newman", TODAY)
        self.assertEqual(["Both"], [e["title"] for e in out["released_books"]])
        self.assertEqual([], out["released_other_formats"])

    def test_one_empty_group_is_not_nothing_found(self):
        out = server.find_by_author(FakeCatalog([book("B", "2020-01-01", authors=["Sam Newman"])], [], [], []),
                                    "Sam Newman", TODAY)
        self.assertNotIn("message", server.with_nothing_found(out, "Sam Newman", TODAY))

    def test_an_author_with_only_books(self):
        books = [book("One", "2019-01-01", authors=["Sam Newman"]), book("Two", "2021-01-01", authors=["Sam Newman"])]
        out = server.find_by_author(FakeCatalog(books, [], [], []), "Sam Newman", TODAY)
        self.assertEqual(["Two", "One"], [e["title"] for e in out["released_books"]])
        self.assertEqual([], out["released_other_formats"] + out["scheduled_other_formats"])

    def test_an_author_with_nothing_gets_the_plain_message(self):
        out = server.find_by_author(FakeCatalog(), "Sam Newman", TODAY)
        self.assertEqual([], out["released_books"])
        self.assertIn("Nothing found", server.with_nothing_found(out, "Sam Newman", TODAY)["message"])

    def test_scheduled_books_stay_apart_from_released_books(self):
        mine = [book("Old", "2020-01-01", authors=["Sam Newman"])]
        soon = [book("Next", "2027-02-01", authors=["Sam Newman"])]
        out = server.find_by_author(FakeCatalog(mine, soon, [], []), "Sam Newman", TODAY)
        self.assertEqual(["Old"], [e["title"] for e in out["released_books"]])
        self.assertEqual(["Next"], [e["title"] for e in out["scheduled_books"]])
        self.assertEqual([], out["scheduled_other_formats"])

    def test_a_topic_that_names_an_author_points_to_find_by_author(self):
        items = [book(f"B{i}", "2025-01-01", authors=["Neal Ford", "X Y"]) for i in range(3)]
        out = server.find_released(FakeCatalog(items), "Neal Ford forthcoming", TODAY)
        self.assertNotIn("released", out)
        self.assertIn("find_by_author", out["message"])
        self.assertIn("Neal Ford", out["message"])

    def test_the_same_pointer_serves_find_scheduled(self):
        items = [book(f"B{i}", "2027-01-01", authors=["Neal Ford"]) for i in range(3)]
        self.assertIn("find_by_author", server.find_scheduled(FakeCatalog(items), "Neal Ford", TODAY)["message"])

    def test_a_topic_that_is_not_a_name_is_not_redirected(self):
        items = [book(f"B{i}", "2025-01-01", authors=["Neal Ford"]) for i in range(3)]
        out = server.find_released(FakeCatalog(items), "software architecture", TODAY)
        self.assertEqual(3, len(out["released"]))

    def test_one_or_two_items_by_a_namesake_do_not_redirect(self):
        items = [book("A", "2025-01-01", authors=["Neal Ford"]), book("B", "2025-01-01", authors=["Neal Ford"])]
        self.assertIn("released", server.find_released(FakeCatalog(items), "Neal Ford", TODAY))


# An item as the catalog returns it (search_oreilly_content, 2026-11-17).
RECORDED_VIDEO = {
    "url": "https://learning.oreilly.com/videos/-/9780135480892/?orm_source=mcp", "page_count": None,
    "title": "Building Intelligent AI Agents", "publication_date": "2025-09-19", "live_event_start_dates": None,
    "marketing_type": "on-demand course", "publisher_names": ["Pearson"], "ourn": "urn:orm:video:9780135480892",
    "authors": ["Bruce Hopkins"], "tags": ["structured-learning"], "image_url": "https://example.test/i.jpg",
    "duration": 9089, "display_format": "video", "relevance_score": 6.167e-05}


def tax_book(i):
    """A catalog item recorded for the tax-law author who shares a name with the AI author."""
    return book(f"Tax Law {i}", "2020-05-01", authors=["Bruce R. Hopkins"],
                tags=["Nonprofit law", "Tax"], publisher_names=["Wiley"])


class SameNameAuthorTest(unittest.TestCase):
    def catalog(self):
        ai_book = book("AI Agents", "2026-03-01", authors=["Bruce Hopkins"], tags=["AI", "Agents"])
        course = {**event("Agents Live", ["2026-11-19T16:00:00Z"]), "authors": ["Bruce Hopkins"], "tags": ["AI"]}
        return FakeCatalog([ai_book, *[tax_book(i) for i in range(15)]], [], [], [], [course])

    def test_two_entries_for_one_name_are_returned_as_separate_groups(self):
        out = server.find_by_author(self.catalog(), "Bruce Hopkins", TODAY)
        self.assertEqual(["Bruce Hopkins", "Bruce R. Hopkins"], [g["author"] for g in out["authors"]])
        ai, tax = out["authors"]
        self.assertEqual(["AI Agents"], [b["title"] for b in ai["released_books"]])
        self.assertEqual(["Agents Live"], [e["title"] for e in ai["upcoming_live_events"]])
        self.assertEqual(15, len(tax["released_books"]))
        self.assertEqual(15, tax["item_counts"]["released_books"])
        self.assertEqual(["Nonprofit law", "Tax", "Tax Law 0", "Tax Law 1", "Tax Law 2"], tax["topics"])
        self.assertEqual(["Wiley"], tax["publishers"])
        self.assertEqual(["AI", "Agents", "AI Agents", "Agents Live"], ai["topics"])
        self.assertNotIn("released_books", out)

    def test_the_result_says_the_name_matches_more_than_one_author(self):
        out = server.find_by_author(self.catalog(), "Bruce Hopkins", TODAY)
        self.assertIn("2 different author entries", out["message"])
        self.assertIn('"Bruce R. Hopkins"', out["message"])

    def test_a_missing_list_note_stays_beside_the_same_name_message(self):
        catalog = FailingNthCatalog({5}, [tax_book(1), book("B", "2020-01-01", authors=["Bruce Hopkins"])], [], [], [])
        out = server.find_by_author(catalog, "Bruce Hopkins", TODAY)
        self.assertIn("different author entries", out["message"])
        self.assertIn("live events could not be searched", out["message"])

    def test_topics_use_tags_then_titles_and_skip_what_is_not_text(self):
        items = [{"title": "A", "tags": []}, {"title": "B", "tags": ["x", 5, None, ["y"]]}, {"title": "C"}]
        self.assertEqual(["x", "A", "B", "C"], server.topics_of(items))
        self.assertEqual(["A", "B"], server.topics_of([{"title": "A"}, {"title": "B"}]))

    def test_a_recorded_item_gives_its_tag_format_and_publisher(self):
        other = {**RECORDED_VIDEO, "authors": ["Bruce R. Hopkins"], "url": "u2", "tags": []}
        out = server.find_by_author(FakeCatalog([], [], [RECORDED_VIDEO, other], []), "Bruce Hopkins", TODAY)
        ai = out["authors"][0]
        self.assertEqual("Bruce Hopkins", ai["author"])
        self.assertEqual(["structured-learning", "Building Intelligent AI Agents"], ai["topics"])
        self.assertEqual(["on-demand course"], ai["formats"])
        self.assertEqual(["Pearson"], ai["publishers"])
        self.assertEqual("2 h 31 min", ai["released_other_formats"][0]["duration"])

    def test_an_item_listing_two_matching_strings_is_in_both_groups(self):
        both = book("Joint", "2021-01-01", authors=["Bruce Hopkins", "Bruce R. Hopkins"])
        out = server.find_by_author(FakeCatalog([both], [], [], []), "Bruce Hopkins", TODAY)
        self.assertEqual([1, 1], [g["item_counts"]["released_books"] for g in out["authors"]])

    def test_one_entry_keeps_the_flat_result_with_no_groups(self):
        out = server.find_by_author(FakeCatalog([tax_book(1)], [], [], []), "Bruce Hopkins", TODAY)
        self.assertNotIn("authors", out)
        self.assertNotIn("message", out)
        self.assertEqual(1, len(out["released_books"]))


class DurationTest(unittest.TestCase):
    def test_seconds_become_hours_and_minutes(self):
        cases = {37854: "10 h 31 min", 3600: "1 h", 2700: "45 min",
                 7260: "2 h 1 min", 30: "30 s", 59: "59 s", 60: "1 min"}
        for seconds, text in cases.items():
            self.assertEqual(text, server.human_duration(seconds), seconds)

    def test_a_value_that_is_not_seconds_is_returned_as_is(self):
        for value in ("10h", None, True, -5):
            self.assertEqual(value, server.human_duration(value))

    def test_a_recorded_course_shows_no_raw_seconds(self):
        course = {"title": "Course", "authors": ["A. Author"], "marketing_type": "course", "duration": 37854,
                  "publication_date": "2025-01-01", "url": "u"}
        out = server.shape(course, TODAY)
        self.assertEqual("10 h 31 min", out["duration"])
        self.assertNotIn("37854", json.dumps(out))

    def test_an_item_without_duration_has_no_duration_field(self):
        self.assertNotIn("duration", server.shape(book("B", "2020-01-01"), TODAY))


class NameEdgeTest(unittest.TestCase):
    def test_a_name_with_no_usable_words_asks_for_a_full_name_and_searches_nothing(self):
        for name in ("J", "Jr", "A. B."):
            catalog = FakeCatalog([book("B", "2025-01-01")], [])
            out = server.find_by_author(catalog, name, TODAY)
            self.assertIn("full name", out["message"], name)
            self.assertEqual([], catalog.calls)

    def test_a_name_in_another_script_matches_itself_only(self):
        wanted = server.name_tokens("\u674e\u660e")
        self.assertTrue(server.has_author({"authors": ["\u674e\u660e"]}, wanted))
        self.assertFalse(server.has_author({"authors": ["\u738b\u82b3"]}, wanted))

    def test_a_name_written_surname_first_works_through_find_by_author(self):
        mine = book("Mine", "2025-01-01", authors=["Neal Ford"])
        out = server.find_by_author(FakeCatalog([mine], []), "Ford, Neal", TODAY)
        self.assertEqual(["Mine"], [e["title"] for e in out["released_books"]])

    def test_a_publisher_or_a_longer_topic_is_not_taken_for_a_person(self):
        items = [book(f"B{i}", "2025-01-01", authors=["Google Cloud"], publisher_names=["Google Cloud"])
                 for i in range(3)]
        self.assertIn("released", server.find_released(FakeCatalog(items), "Google Cloud", TODAY))
        people = [book(f"P{i}", "2025-01-01", authors=["Neal Ford"]) for i in range(3)]
        out = server.find_released(FakeCatalog(people), "Neal Ford and the history of software architecture", TODAY)
        self.assertIn("released", out)

    def test_live_events_by_a_person_do_not_trigger_the_scheduled_pointer(self):
        events = [event(f"E{i}", ["2026-12-01"]) | {"authors": ["Neal Ford"]} for i in range(3)]
        out = server.find_scheduled(FakeCatalog(events), "Neal Ford", TODAY)
        self.assertNotIn("find_by_author", json.dumps(out))

    def test_the_pointer_is_not_an_error(self):
        items = [book(f"B{i}", "2025-01-01", authors=["Neal Ford"]) for i in range(3)]
        result = server.call_tool("find_released", {"topic": "Neal Ford"}, FakeCatalog(items), TODAY)
        self.assertFalse(result["isError"])
        self.assertIn("find_by_author", json.loads(result["content"][0]["text"])["message"])


class TitleTest(unittest.TestCase):
    def test_find_title_has_no_date_filter_and_ten_items(self):
        catalog = FakeCatalog([])
        server.find_title(catalog, "Architecture as Code", TODAY)
        self.assertEqual({"query": "Architecture as Code", "n_items": 10}, catalog.calls[0])

    def test_find_title_returns_released_and_scheduled_best_match_first(self):
        items = [book("Weak", "2019-01-01", relevance_score=0.2), book("Future", "2027-02-25", relevance_score=0.9),
                 book("Mid", "2020-01-01", relevance_score=0.5)]
        out = server.find_title(FakeCatalog(items), "x", TODAY)["items"]
        self.assertEqual(["Future", "Mid", "Weak"], [e["title"] for e in out])
        self.assertEqual("Scheduled", out[0]["status"])
        self.assertEqual("Released", out[1]["status"])


class NothingFoundAndRepeatTest(unittest.TestCase):
    def text(self, result):
        return json.loads(result["content"][0]["text"])

    def test_an_empty_search_says_nothing_was_found_and_is_not_an_error(self):
        result = server.call_tool("find_released", {"topic": "zzz"}, FakeCatalog([]), TODAY)
        self.assertFalse(result["isError"])
        self.assertEqual("Nothing found for 'zzz' in the O'Reilly catalog as of 2026-10-20.",
                         self.text(result)["message"])

    def test_a_search_with_results_has_no_message(self):
        result = server.call_tool("find_released", {"topic": "x"}, FakeCatalog([book("B", "2026-01-01")]), TODAY)
        self.assertNotIn("message", self.text(result))

    def test_an_author_search_with_only_other_peoples_items_says_nothing_was_found(self):
        result = server.call_tool("find_by_author", {"name": "Neal Ford"},
                                  FakeCatalog([book("B", "2026-01-01", authors=["Someone Else"])], []), TODAY)
        self.assertIn("Nothing found", self.text(result)["message"])

    def test_the_same_search_within_the_window_gets_the_same_results_with_a_note(self):
        clock = [100.0]
        recent = server.RecentCalls(lambda: clock[0], 20)
        catalog = FakeCatalog([book("B", "2026-01-01")], [book("B", "2026-01-01")])
        first = server.call_tool("find_released", {"topic": "Vector  DBs"}, catalog, TODAY, recent=recent)
        clock[0] = 110.0
        again = server.call_tool("find_released", {"topic": "vector dbs"}, catalog, TODAY, recent=recent)
        self.assertIn("released", self.text(first))
        self.assertEqual(server.REPEAT_NOTE, self.text(again)["repeat"])
        self.assertEqual(self.text(first)["released"], self.text(again)["released"])
        self.assertNotIn("repeat", self.text(first))
        self.assertEqual(1, len(catalog.calls))

    def test_an_empty_title_or_events_search_says_nothing_was_found(self):
        for tool, key in (("find_title", "title"), ("find_live_events", "topic")):
            result = server.call_tool(tool, {key: "zzz"}, FakeCatalog([]), TODAY)
            self.assertIn("Nothing found", self.text(result)["message"], tool)
            self.assertFalse(result["isError"])

    def test_handle_passes_the_thread_and_the_repeat_guard_through(self):
        recent = server.RecentCalls(lambda: 1.0, 20)
        catalog = FakeCatalog([book("B", "2026-01-01")], [book("B", "2026-01-01")])

        def ask(thread):
            message = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
                "name": "find_released", "arguments": {"topic": "x"}, "_meta": {"threadId": thread}}}
            reply = server.handle(message, catalog, "UTC", lambda: NOW, recent)
            return json.loads(reply["result"]["content"][0]["text"])
        first = ask("t1")
        self.assertIn("released", first)
        again = ask("t1")
        self.assertEqual(server.REPEAT_NOTE, again["repeat"])
        self.assertEqual(first["released"], again["released"])
        self.assertIn("released", ask("t2"))

    def test_serve_keeps_one_guard_across_messages(self):
        catalog = FakeCatalog([book("B", "2026-01-01")], [book("B", "2026-01-01")])
        call = ('{"jsonrpc":"2.0","id":%d,"method":"tools/call","params":{"name":"find_released",'
                '"arguments":{"topic":"x"}}}\n')
        stdout = io.StringIO()
        server.serve(catalog, io.StringIO(call % 1 + call % 2), stdout)
        replies = [json.loads(line) for line in stdout.getvalue().splitlines()]
        texts = [json.loads(r["result"]["content"][0]["text"]) for r in replies]
        self.assertIn("released", texts[0])
        self.assertEqual(texts[0]["released"], texts[1]["released"])
        self.assertEqual(server.REPEAT_NOTE, texts[1]["repeat"])

    def test_a_repeat_of_nothing_found_is_also_answered_from_memory(self):
        recent = server.RecentCalls(lambda: 1.0, 20)
        catalog = FakeCatalog([], [])
        server.call_tool("find_released", {"topic": "zzz"}, catalog, TODAY, recent=recent)
        again = server.call_tool("find_released", {"topic": "zzz"}, catalog, TODAY, recent=recent)
        self.assertEqual(server.REPEAT_NOTE, self.text(again)["repeat"])
        self.assertIn("Nothing found", self.text(again)["message"])

    def test_a_second_caller_of_the_same_search_gets_the_data_not_just_a_note(self):
        recent = server.RecentCalls(lambda: 1.0, 20)
        catalog = FakeCatalog([], [], [], [], [], [])
        server.call_tool("find_by_author", {"name": "Bruce Hopkins"}, catalog, TODAY, recent=recent)
        again = server.call_tool("find_by_author", {"name": "Bruce Hopkins"}, catalog, TODAY, recent=recent)
        body = self.text(again)
        self.assertIn("released_books", body)
        self.assertIn("upcoming_live_events", body)

    def test_a_failed_search_is_not_remembered(self):
        recent = server.RecentCalls(lambda: 1.0, 20)
        failing = server.call_tool("find_released", {"topic": "x"}, FakeCatalog(error=server.CatalogError("x")),
                                   TODAY, recent=recent)
        self.assertTrue(failing["isError"])
        ok = server.call_tool("find_released", {"topic": "x"}, FakeCatalog([book("B", "2026-01-01")]), TODAY,
                              recent=recent)
        self.assertNotIn("repeat", self.text(ok))

    def test_the_same_search_after_the_window_runs_again(self):
        clock = [100.0]
        recent = server.RecentCalls(lambda: clock[0], 20)
        catalog = FakeCatalog([book("B", "2026-01-01")], [book("B", "2026-01-01")])
        server.call_tool("find_released", {"topic": "x"}, catalog, TODAY, recent=recent)
        clock[0] = 121.0
        server.call_tool("find_released", {"topic": "x"}, catalog, TODAY, recent=recent)
        self.assertEqual(2, len(catalog.calls))

    def test_a_different_argument_or_tool_is_not_a_repeat(self):
        recent = server.RecentCalls(lambda: 1.0, 20)
        catalog = FakeCatalog([], [], [])
        server.call_tool("find_released", {"topic": "x"}, catalog, TODAY, recent=recent)
        server.call_tool("find_released", {"topic": "y"}, catalog, TODAY, recent=recent)
        server.call_tool("find_scheduled", {"topic": "x"}, catalog, TODAY, recent=recent)
        self.assertEqual(3, len(catalog.calls))

    def test_two_threads_asking_the_same_thing_both_get_results(self):
        recent = server.RecentCalls(lambda: 1.0, 20)
        catalog = FakeCatalog([book("B", "2026-01-01")], [book("B", "2026-01-01")])
        for thread in ("t1", "t2"):
            server.call_tool("find_released", {"topic": "x"}, catalog, TODAY, recent=recent,
                             meta={"threadId": thread})
        self.assertEqual(2, len(catalog.calls))

    def test_a_failed_search_is_not_remembered_so_a_retry_still_fails(self):
        recent = server.RecentCalls(lambda: 1.0, 20)
        catalog = FakeCatalog(error=server.CatalogError("down"))
        for _ in range(2):
            self.assertTrue(server.call_tool("find_released", {"topic": "x"}, catalog, TODAY, recent=recent)["isError"])
        self.assertEqual(2, len(catalog.calls))


class ToolCallTest(unittest.TestCase):
    def test_a_missing_argument_is_an_error_the_model_can_read(self):
        result = server.call_tool("find_released", {}, FakeCatalog(), TODAY)
        self.assertTrue(result["isError"])
        self.assertIn("needs its one text argument", result["content"][0]["text"])

    def test_an_argument_that_is_not_text_is_refused(self):
        self.assertTrue(server.call_tool("find_by_author", {"name": ["a"]}, FakeCatalog(), TODAY)["isError"])

    def test_a_very_long_argument_is_refused(self):
        long = "x" * (server.MAX_ARGUMENT_CHARS + 1)
        self.assertTrue(server.call_tool("find_released", {"topic": long}, FakeCatalog(), TODAY)["isError"])

    def test_an_unreachable_catalog_is_a_clear_failure(self):
        catalog = FakeCatalog(error=server.CatalogError("the catalog is unreachable (URLError)"))
        result = server.call_tool("find_released", {"topic": "x"}, catalog, TODAY)
        self.assertTrue(result["isError"])
        self.assertEqual("The O'Reilly catalog could not be searched: the catalog is unreachable (URLError)",
                         result["content"][0]["text"])

    def test_an_empty_result_is_not_an_error(self):
        result = server.call_tool("find_released", {"topic": "zzz"}, FakeCatalog([]), TODAY)
        self.assertFalse(result["isError"])
        self.assertEqual([], json.loads(result["content"][0]["text"])["released"])


class ProtocolTest(unittest.TestCase):
    def reply(self, message):
        return server.handle(message, FakeCatalog(), "UTC", lambda: NOW)

    def test_initialize_answers_with_the_clients_protocol_version(self):
        out = self.reply({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                          "params": {"protocolVersion": "2025-06-18"}})
        self.assertEqual("2025-06-18", out["result"]["protocolVersion"])
        self.assertIn("tools", out["result"]["capabilities"])

    def test_a_notification_gets_no_reply(self):
        self.assertIsNone(self.reply({"jsonrpc": "2.0", "method": "notifications/initialized"}))

    def test_tools_list_names_the_five_tools_with_one_argument_each(self):
        tools = self.reply({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})["result"]["tools"]
        self.assertEqual(["find_released", "find_scheduled", "find_by_author", "find_title", "find_live_events"],
                         [t["name"] for t in tools])
        for tool in tools:
            self.assertEqual(1, len(tool["inputSchema"]["properties"]))

    def test_an_unknown_tool_is_a_protocol_error(self):
        out = self.reply({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "search"}})
        self.assertEqual(-32602, out["error"]["code"])

    def test_an_unknown_method_is_a_protocol_error(self):
        self.assertEqual(-32601, self.reply({"jsonrpc": "2.0", "id": 4, "method": "nope"})["error"]["code"])

    def test_serve_answers_line_by_line_and_survives_garbage(self):
        stdin = io.StringIO('{"jsonrpc":"2.0","id":1,"method":"ping"}\nnot json\n\n')
        stdout = io.StringIO()
        server.serve(FakeCatalog(), stdin, stdout)
        lines = [json.loads(line) for line in stdout.getvalue().splitlines()]
        self.assertEqual({}, lines[0]["result"])
        self.assertEqual(-32700, lines[1]["error"]["code"])


def call_with(meta, default_zone="UTC", now=NOW):
    """The text result of a find_released call carrying this _meta."""
    params = {"name": "find_released", "arguments": {"topic": "x"}}
    if meta is not _ABSENT:
        params["_meta"] = meta
    reply = server.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params},
                          FakeCatalog([]), default_zone, lambda: now)
    return json.loads(reply["result"]["content"][0]["text"])


_ABSENT = object()


class RequesterDateTest(unittest.TestCase):
    def test_the_request_date_wins_over_everything(self):
        out = call_with({"requestDate": "2026-03-04", "timeZone": "Asia/Tokyo"}, "UTC")
        self.assertEqual("2026-03-04", out["today"])
        self.assertEqual("the request date", out["dateSource"])

    def test_a_time_zone_gives_the_date_in_that_zone(self):
        evening = datetime.datetime(2026, 10, 20, 20, 0, tzinfo=datetime.UTC)
        out = call_with({"timeZone": "Asia/Tokyo"}, "UTC", evening)
        self.assertEqual("2026-10-21", out["today"])
        self.assertEqual("the request time zone Asia/Tokyo", out["dateSource"])

    def test_a_request_at_2330_in_los_angeles_is_still_that_date_after_utc_rolled_over(self):
        now = datetime.datetime(2026, 10, 21, 6, 30, tzinfo=datetime.UTC)  # 23:30 PDT on the 20th
        self.assertEqual("2026-10-21", call_with(_ABSENT, "UTC", now)["today"])
        out = call_with({"timeZone": "America/Los_Angeles"}, "UTC", now)
        self.assertEqual("2026-10-20", out["today"])

    def test_without_meta_the_default_zone_is_used_and_named(self):
        now = datetime.datetime(2026, 10, 21, 6, 30, tzinfo=datetime.UTC)
        out = call_with(_ABSENT, "America/New_York", now)
        self.assertEqual("2026-10-21", out["today"])
        self.assertEqual("the default time zone America/New_York", out["dateSource"])

    def test_the_default_zone_is_utc_when_nothing_is_set(self):
        out = call_with(_ABSENT)
        self.assertEqual("2026-10-20", out["today"])
        self.assertEqual("the default time zone UTC", out["dateSource"])

    def test_malformed_meta_values_fall_back(self):
        for meta in ({"requestDate": "tomorrow"}, {"requestDate": 20261020}, {"timeZone": "Mars/Base"},
                     {"timeZone": 5}, {"requestDate": "2026-13-45"}, "not an object", None, []):
            out = call_with(meta)
            self.assertEqual("2026-10-20", out["today"], meta)
            self.assertEqual("the default time zone UTC", out["dateSource"], meta)

    def test_the_requesters_local_date_time_gives_their_date(self):
        out = call_with({"localDateTime": "2026-10-24T09:15:00", "timeZone": "Asia/Tokyo"})
        self.assertEqual("2026-10-24", out["today"])
        self.assertEqual("the request local time", out["dateSource"])

    def test_the_request_date_still_wins_over_the_local_date_time(self):
        out = call_with({"requestDate": "2026-10-25", "localDateTime": "2026-10-24T09:15:00"})
        self.assertEqual("2026-10-25", out["today"])

    def test_an_unreadable_local_date_time_falls_back_to_the_time_zone(self):
        evening = datetime.datetime(2026, 10, 20, 20, 0, tzinfo=datetime.UTC)
        for bad in ("tomorrow", "2026-10-24", "2026-13-45T09:00:00", 5, "", None, []):
            out = call_with({"localDateTime": bad, "timeZone": "Asia/Tokyo"}, "UTC", evening)
            self.assertEqual("2026-10-21", out["today"], bad)
            self.assertEqual("the request time zone Asia/Tokyo", out["dateSource"], bad)

    def test_the_meta_kubemoot_sends_for_a_californian_is_used(self):
        # 09:15 on the 24th in Los Angeles is already the 24th, 16:15, in UTC; the server clock is far later.
        meta = {"timeZone": "America/Los_Angeles", "localDateTime": "2026-10-24T09:15:00", "requestDate": "2026-10-24"}
        later = datetime.datetime(2026, 11, 30, 3, 0, tzinfo=datetime.UTC)
        out = call_with(meta, "UTC", later)
        self.assertEqual("2026-10-24", out["today"])
        self.assertEqual("the request date", out["dateSource"])

    def test_a_bad_default_zone_falls_back_to_utc(self):
        self.assertEqual("the default time zone UTC", call_with(_ABSENT, "Not/AZone")["dateSource"])

    def test_the_date_is_never_taken_from_the_arguments(self):
        arguments = {"topic": "x", "today": "1999-01-01", "requestDate": "1999-01-01"}
        params = {"name": "find_released", "arguments": arguments}
        reply = server.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params},
                              FakeCatalog([]), "UTC", lambda: NOW)
        self.assertEqual("2026-10-20", json.loads(reply["result"]["content"][0]["text"])["today"])

    def test_the_status_labels_follow_the_requesters_date(self):
        catalog = FakeCatalog([book("B", "2026-10-21", authors=["N Nn"])])
        reply = server.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
            "name": "find_by_author", "arguments": {"name": "N Nn"}, "_meta": {"requestDate": "2026-10-21"}}},
            catalog, "UTC", lambda: NOW)
        payload = json.loads(reply["result"]["content"][0]["text"])
        self.assertEqual("Released", payload["released_books"][0]["status"])


class Gateway(BaseHTTPRequestHandler):
    """A stand-in for the crew's MCP gateway tool endpoint."""
    status = 200
    reply = None
    seen: ClassVar[dict] = {}

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        type(self).seen = {"path": self.path, "headers": dict(self.headers), "body": body}
        results = {"search_results": {"u1": book("Served", "2026-01-01")}}
        reply = type(self).reply
        if reply is None:
            reply = {"isError": False, "content": json.dumps(results)}
        self.send_response(type(self).status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(reply).encode())

    def log_message(self, *args):
        pass


class GatewayHttpTest(unittest.TestCase):
    def setUp(self):
        Gateway.status, Gateway.reply, Gateway.seen = 200, None, {}
        self.httpd = HTTPServer(("127.0.0.1", 0), Gateway)
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.catalog = server.GatewayCatalog(f"http://127.0.0.1:{self.httpd.server_port}/")

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()

    def test_the_search_goes_to_the_gateway_tool_endpoint_with_only_the_arguments(self):
        items = self.catalog.search({"query": "x", "n_items": 25})
        self.assertEqual("/tools/search_oreilly_content/call", Gateway.seen["path"])
        self.assertEqual({"arguments": {"query": "x", "n_items": 25}}, Gateway.seen["body"])
        self.assertEqual("Served", items[0]["title"])

    def test_no_key_or_auth_header_is_sent(self):
        self.catalog.search({"query": "x"})
        self.assertNotIn("Authorization", Gateway.seen["headers"])
        self.assertNotIn("X-Api-Key", Gateway.seen["headers"])

    def test_a_tool_error_from_the_gateway_is_a_clear_failure(self):
        Gateway.reply = {"isError": True, "content": "Tool not found: search_oreilly_content"}
        with self.assertRaises(server.CatalogError) as raised:
            self.catalog.search({"query": "x"})
        self.assertEqual("the gateway said: Tool not found: search_oreilly_content", str(raised.exception))

    def test_a_sign_in_problem_from_the_gateway_is_named_as_a_reconnect(self):
        for said in ("O'Reilly rejected your sign-in. Connect your O'Reilly account again and ask again.",
                     "Your O'Reilly connection no longer works. Connect your O'Reilly account again and ask again.",
                     "Your O'Reilly sign-in expired. Sign in again and ask again."):
            Gateway.reply = {"isError": True, "content": said}
            with self.assertRaises(server.CatalogError) as raised:
                self.catalog.search({"query": "x"})
            self.assertIn("your O'Reilly account needs reconnecting", str(raised.exception))
            self.assertNotIsInstance(raised.exception, server.EntitlementError)

    def test_a_sign_in_without_the_tool_says_so_with_where_it_was_rejected(self):
        Gateway.reply = {"isError": True, "content": "Your O'Reilly sign-in does not include the tool "
                         "ask_oreilly_experts (HTTP 401 at api.example/api/expert/v1/mcp)."}
        with self.assertRaises(server.EntitlementError) as raised:
            self.catalog.search({"query": "x"})
        self.assertIn("Your O'Reilly sign-in does not include the Expert tools "
                      "(HTTP 401 at api.example/api/expert/v1/mcp).", str(raised.exception))
        self.assertNotIn("reconnecting", str(raised.exception))
        self.assertNotIn("not an existing tool", str(raised.exception))

    def test_another_gateway_error_is_not_called_a_reconnect(self):
        Gateway.reply = {"isError": True, "content": "Server not reachable: timeout"}
        with self.assertRaises(server.CatalogError) as raised:
            self.catalog.search({"query": "x"})
        self.assertNotIn("reconnecting", str(raised.exception))

    def test_an_upstream_message_without_results_is_a_clear_failure(self):
        Gateway.reply = {"isError": False, "content": "Input validation error: '2' is not of type 'integer'"}
        with self.assertRaises(server.CatalogError) as raised:
            self.catalog.search({"query": "x"})
        self.assertIn("the catalog did not return results: Input validation error", str(raised.exception))

    def test_a_long_upstream_message_is_cut(self):
        Gateway.reply = {"isError": True, "content": "x" * 1000}
        with self.assertRaises(server.CatalogError) as raised:
            self.catalog.search({"query": "x"})
        self.assertLess(len(str(raised.exception)), 200)

    def test_an_http_error_from_the_gateway_is_a_clear_failure(self):
        Gateway.status = 503
        with self.assertRaises(server.CatalogError) as raised:
            self.catalog.search({"query": "x"})
        self.assertIn("HTTP 503", str(raised.exception))

    def test_an_unreachable_gateway_is_a_clear_failure(self):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            closed_port = probe.getsockname()[1]
        with self.assertRaises(server.CatalogError) as raised:
            server.GatewayCatalog(f"http://127.0.0.1:{closed_port}").search({"query": "x"})
        self.assertIn("unreachable", str(raised.exception))

    def test_a_reply_that_is_not_the_gateway_shape_fails(self):
        for reply in ([], "text", {"nope": 1}, {"content": None}):
            Gateway.reply = reply
            with self.assertRaises(server.CatalogError):
                self.catalog.search({"query": "x"})

    def test_a_tool_failure_reaches_the_model_as_an_mcp_error_result(self):
        Gateway.reply = {"isError": True, "content": "Tool not found: search_oreilly_content"}
        result = server.call_tool("find_released", {"topic": "x"}, self.catalog, TODAY)
        self.assertTrue(result["isError"])
        self.assertTrue(result["content"][0]["text"].startswith("The O'Reilly catalog could not be searched:"))

    def test_the_reply_is_bounded(self):
        class Big:
            def read(self, limit):
                return b"x" * limit

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False
        with self.assertRaises(server.CatalogError):
            server.GatewayCatalog("http://x", opener=lambda request, timeout: Big()).search({})

    def test_a_connection_cut_mid_reply_is_a_clear_failure(self):
        class Cut:
            def read(self, limit):
                raise http.client.IncompleteRead(b"part")

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False
        with self.assertRaises(server.CatalogError) as raised:
            server.GatewayCatalog("http://x", opener=lambda request, timeout: Cut()).search({})
        self.assertIn("unreachable", str(raised.exception))

    def test_the_timeout_is_passed_and_a_timeout_is_a_clear_failure(self):
        seen = []

        def opener(request, timeout):
            seen.append(timeout)
            raise TimeoutError("slow")
        with self.assertRaises(server.CatalogError) as raised:
            server.GatewayCatalog("http://x", opener=opener).search({})
        self.assertEqual([server.TIMEOUT_SECONDS], seen)
        self.assertIn("unreachable", str(raised.exception))

    def test_an_http_error_object_from_the_opener_is_translated(self):
        def opener(request, timeout):
            raise urllib.error.HTTPError(request.full_url, 502, "bad", {}, None)
        with self.assertRaises(server.CatalogError):
            server.GatewayCatalog("http://x", opener=opener).search({})


class RobustnessTest(unittest.TestCase):
    def test_a_message_that_is_not_an_object_gets_an_error_reply(self):
        for message in ([], 5, "x"):
            self.assertEqual(-32600, server.handle(message, FakeCatalog())["error"]["code"])

    def test_params_that_are_not_an_object_are_ignored(self):
        out = server.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [1]}, FakeCatalog())
        self.assertEqual(5, len(out["result"]["tools"]))

    def test_arguments_that_are_not_an_object_are_refused(self):
        self.assertTrue(server.call_tool("find_released", ["x"], FakeCatalog(), TODAY)["isError"])

    def test_a_catalog_item_that_is_not_an_object_is_skipped(self):
        results = {"search_results": {"a": "junk", "b": book("B", "2026-01-01")}}
        items = server.items_from(json.dumps({"isError": False, "content": json.dumps(results)}))
        self.assertEqual(["B"], [i["title"] for i in items])

    def test_an_item_with_odd_field_types_is_an_error_not_a_crash(self):
        result = server.call_tool("find_released", {"topic": "x"}, FakeCatalog([{"publication_date": 20260101}]), TODAY)
        self.assertTrue(result["isError"])

    def test_any_failure_in_one_message_leaves_the_server_running(self):
        class Boom:
            def search(self, arguments):
                raise RuntimeError("secret detail " + KEY)
        stdin = io.StringIO('{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"find_released",'
                            '"arguments":{"topic":"x"}}}\n{"jsonrpc":"2.0","id":2,"method":"ping"}\n')
        stdout = io.StringIO()
        server.serve(Boom(), stdin, stdout)
        replies = [json.loads(line) for line in stdout.getvalue().splitlines()]
        self.assertEqual(-32603, replies[0]["error"]["code"])
        self.assertEqual({}, replies[1]["result"])
        self.assertNotIn(KEY, stdout.getvalue())

    def test_a_missing_time_zone_database_falls_back_to_utc(self):
        real = server.zoneinfo.ZoneInfo
        def missing(name):
            raise server.zoneinfo.ZoneInfoNotFoundError(name)
        server.zoneinfo.ZoneInfo = missing
        try:
            today, source = server.resolve_today(None, "UTC", NOW)
        finally:
            server.zoneinfo.ZoneInfo = real
        self.assertEqual((TODAY, "the default time zone UTC"), (today, source))

    def test_a_catalog_call_times_out_within_fifteen_seconds(self):
        self.assertLessEqual(server.TIMEOUT_SECONDS, 15)


class MainTest(unittest.TestCase):
    def test_main_refuses_to_start_without_a_gateway_url(self):
        saved = {k: os.environ.pop(k, None) for k in ("OREILLY_GATEWAY_URL",)}
        try:
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(2, server.main())
            self.assertIn("OREILLY_GATEWAY_URL must be set", err.getvalue())
        finally:
            for k, v in saved.items():
                if v is not None:
                    os.environ[k] = v


class RecordingCatalog:
    """Answers Expert tool calls with a prepared text, or raises a prepared error, and records them."""

    def __init__(self, text="{}", error=None):
        self.text, self.error, self.calls = text, error, []

    def call(self, tool, arguments):
        self.calls.append((tool, arguments))
        if self.error:
            raise self.error
        return self.text


def ask(catalog, name, arguments, expert=True):
    message = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
    return server.handle(message, catalog, expert=expert)


class ExpertToolsTest(unittest.TestCase):
    def test_the_expert_tools_are_listed_only_when_expert_is_on(self):
        listing = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
        off = [t["name"] for t in server.handle(listing, FakeCatalog())["result"]["tools"]]
        on = [t["name"] for t in server.handle(listing, FakeCatalog(), expert=True)["result"]["tools"]]
        self.assertEqual(5, len(off))
        self.assertEqual(["ask_experts", "get_citation"], on[5:])
        self.assertTrue({"find_released", "find_title"} <= set(off))

    def test_the_tools_use_names_that_do_not_collide_with_the_upstream_tools(self):
        names = {t["name"] for t in server.EXPERT_TOOLS} | {t["name"] for t in server.TOOLS}
        self.assertFalse(names & {server.SEARCH_TOOL, server.ASK_TOOL, server.CITATION_TOOL})

    def test_an_expert_call_is_refused_when_expert_is_off(self):
        out = ask(RecordingCatalog(), "ask_experts", {"question": "q"}, expert=False)
        self.assertEqual(-32602, out["error"]["code"])

    def test_a_question_goes_upstream_with_its_filters(self):
        catalog = RecordingCatalog('{"results": {"results": []}}')
        out = ask(catalog, "ask_experts", {"question": " What is a fixture? ", "author": "A. Author",
                                           "max_results": 3, "junk": "dropped", "context": None})
        self.assertEqual([("ask_oreilly_experts", {"question": "What is a fixture?", "author": "A. Author",
                                                   "max_results": 3})], catalog.calls)
        self.assertFalse(out["result"]["isError"])
        self.assertEqual('{"results": {"results": []}}', out["result"]["content"][0]["text"])

    def test_a_citation_goes_upstream_by_product_and_offset(self):
        catalog = RecordingCatalog("snippet text")
        out = ask(catalog, "get_citation", {"product_id": "9781098139575", "offset": 662})
        self.assertEqual([("get_oreilly_citation", {"product_id": "9781098139575", "offset": 662})], catalog.calls)
        self.assertEqual("snippet text", out["result"]["content"][0]["text"])

    def test_malformed_arguments_are_errors_and_call_nothing(self):
        for name, arguments in (("ask_experts", {}), ("ask_experts", {"question": "  "}),
                                ("ask_experts", {"question": "x" * 1001}), ("ask_experts", {"question": 5}),
                                ("ask_experts", {"question": "q", "max_results": "3"}),
                                ("ask_experts", {"question": "q", "max_results": True}),
                                ("get_citation", {"product_id": "1"}), ("get_citation", {"offset": 1}),
                                ("get_citation", {"product_id": ["1"], "offset": [1]}),
                                ("ask_experts", ["q"])):
            catalog = RecordingCatalog()
            result = ask(catalog, name, arguments)["result"]
            self.assertTrue(result["isError"], (name, arguments))
            self.assertEqual([], catalog.calls)

    def test_an_account_without_the_entitlement_gets_a_plain_tool_result(self):
        catalog = RecordingCatalog(error=server.EntitlementError(server.NO_EXPERT_ACCESS))
        for name, arguments in (("ask_experts", {"question": "q"}),
                                ("get_citation", {"product_id": "1", "offset": 0})):
            result = ask(catalog, name, arguments)["result"]
            self.assertTrue(result["isError"])
            self.assertIn("does not include Expert Intelligence", result["content"][0]["text"])

    def test_a_gateway_reply_carrying_the_403_body_is_the_same_plain_result(self):
        body = ("Error: HTTP 403: {\"error\":\"forbidden\",\"error_description\":"
                "\"The 'xmcp' (Expert MCP) permission is required.\"}")
        reply = json.dumps({"isError": True, "content": body})
        catalog = server.GatewayCatalog("http://gw", opener=lambda *a, **k: io.BytesIO(reply.encode()))
        result = ask(catalog, "ask_experts", {"question": "q"})["result"]
        self.assertTrue(result["isError"])
        self.assertEqual(server.NO_EXPERT_ACCESS, result["content"][0]["text"])
        self.assertNotIn("xmcp", result["content"][0]["text"])

    def test_an_http_403_from_the_gateway_is_the_same_plain_result(self):
        def opener(request, timeout):
            raise urllib.error.HTTPError(request.full_url, 403, "no", {}, None)
        catalog = server.GatewayCatalog("http://gw", opener=opener)
        result = ask(catalog, "get_citation", {"product_id": "1", "offset": 0})["result"]
        self.assertEqual(server.NO_EXPERT_ACCESS, result["content"][0]["text"])

    def test_a_search_on_a_refused_account_says_the_same_and_does_not_crash(self):
        catalog = FakeCatalog(error=server.EntitlementError(server.NO_EXPERT_ACCESS))
        result = server.call_tool("find_released", {"topic": "x"}, catalog, TODAY)
        self.assertTrue(result["isError"])
        self.assertEqual(server.NO_EXPERT_ACCESS, result["content"][0]["text"])

    def test_another_upstream_failure_is_an_error_naming_the_expert_tools(self):
        catalog = RecordingCatalog(error=server.CatalogError("the gateway answered HTTP 502"))
        result = ask(catalog, "ask_experts", {"question": "q"})["result"]
        self.assertTrue(result["isError"])
        self.assertIn("Expert tools could not answer", result["content"][0]["text"])
        self.assertNotIn("Expert Intelligence", result["content"][0]["text"])

    def test_an_unrelated_failure_is_not_taken_for_a_refusal(self):
        reply = json.dumps({"isError": True, "content": "Error: HTTP 500: upstream down"})
        with self.assertRaises(server.CatalogError) as caught:
            server.content_of(reply)
        self.assertNotIsInstance(caught.exception, server.EntitlementError)


class RecordingOpener:
    """A urlopen stand-in that records each request body and answers a search with no items."""

    def __init__(self):
        self.bodies = []

    def __call__(self, request, timeout):
        self.bodies.append(json.loads(request.data))
        return io.BytesIO(json.dumps({"isError": False, "content": json.dumps({"search_results": []})}).encode())


class PerPersonTest(unittest.TestCase):
    """Each person's own O'Reilly access: the asker's context rides on gateway calls, descriptions say whose access."""

    META: ClassVar[dict[str, str]] = {"conversationId": "conv-1", "principalId": "p-abc", "timeZone": "UTC"}

    def call(self, catalog, name, arguments, meta):
        message = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                   "params": {"name": name, "arguments": arguments, "_meta": meta}}
        return server.handle(message, catalog, now_fn=lambda: NOW, expert=True)

    def test_a_search_relays_conversation_and_principal_to_the_gateway(self):
        opener = RecordingOpener()
        catalog = server.GatewayCatalog("http://gw", opener=opener, relay=True)
        self.call(catalog, "find_title", {"title": "x"}, self.META)
        self.assertEqual({"conversationId": "conv-1", "principalId": "p-abc"}, opener.bodies[0]["_meta"])

    def test_an_expert_call_relays_them_too(self):
        opener = RecordingOpener()
        catalog = server.GatewayCatalog("http://gw", opener=opener, relay=True)
        self.call(catalog, "ask_experts", {"question": "q"}, self.META)
        self.assertEqual({"conversationId": "conv-1", "principalId": "p-abc"}, opener.bodies[0]["_meta"])

    def test_nothing_is_relayed_unless_per_person_is_on(self):
        opener = RecordingOpener()
        catalog = server.GatewayCatalog("http://gw", opener=opener)
        self.call(catalog, "find_title", {"title": "x"}, self.META)
        self.assertNotIn("_meta", opener.bodies[0])

    def test_only_the_two_keys_are_relayed_and_only_as_short_text(self):
        opener = RecordingOpener()
        catalog = server.GatewayCatalog("http://gw", opener=opener, relay=True)
        meta = {"conversationId": "c" * 300, "principalId": "p-1", "authorization": "Bearer X", "timeZone": "UTC"}
        self.call(catalog, "find_title", {"title": "x"}, meta)
        self.assertEqual({"principalId": "p-1"}, opener.bodies[0]["_meta"])
        for bad in ({"principalId": 5}, {"principalId": ""}, {"principalId": ["a"]}, None, "text"):
            self.assertEqual({}, server.GatewayCatalog("http://gw", relay=True).scoped(bad)._context)

    def test_a_model_argument_cannot_set_the_relayed_context(self):
        opener = RecordingOpener()
        catalog = server.GatewayCatalog("http://gw", opener=opener, relay=True)
        self.call(catalog, "find_title", {"title": "x", "principalId": "someone-else"}, {"timeZone": "UTC"})
        self.assertNotIn("_meta", opener.bodies[0])
        self.assertNotIn("someone-else", json.dumps(opener.bodies[0]))

    def test_a_call_does_not_keep_the_previous_askers_context(self):
        opener = RecordingOpener()
        catalog = server.GatewayCatalog("http://gw", opener=opener, relay=True)
        self.call(catalog, "find_title", {"title": "one"}, self.META)
        self.call(catalog, "find_title", {"title": "two"}, {"conversationId": "conv-2", "principalId": "p-2"})
        self.assertEqual("conv-2", opener.bodies[1]["_meta"]["conversationId"])
        self.assertEqual("p-2", opener.bodies[1]["_meta"]["principalId"])

    def test_a_fake_catalog_without_relay_still_works(self):
        catalog = FakeCatalog([book("B", "2026-01-01")])
        result = self.call(catalog, "find_title", {"title": "B"}, self.META)["result"]
        self.assertFalse(result["isError"])

    def test_every_description_gets_the_access_sentence(self):
        note = "Results reflect the asking person's own O'Reilly access."
        reply = server.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, FakeCatalog(), expert=True,
                              note=note)
        tools = reply["result"]["tools"]
        self.assertEqual(7, len(tools))
        for tool in tools:
            self.assertEqual(1, tool["description"].count(note), tool["name"])

    def test_no_note_leaves_the_descriptions_unchanged(self):
        plain = server.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, FakeCatalog(), expert=True)
        self.assertEqual(server.tool_listing() + server.expert_listing(), plain["result"]["tools"])

    def test_the_gateways_refusal_text_is_the_plain_entitlement_result(self):
        refusal = ("O'Reilly refused this call: HTTP 403. The asker's O'Reilly account does not include "
                   "this tool.")
        reply = json.dumps({"isError": True, "content": refusal})
        catalog = server.GatewayCatalog("http://gw", opener=lambda *a, **k: io.BytesIO(reply.encode()), relay=True)
        result = self.call(catalog, "ask_experts", {"question": "q"}, self.META)["result"]
        self.assertTrue(result["isError"])
        self.assertEqual(server.NO_EXPERT_ACCESS, result["content"][0]["text"])

    def test_main_turns_relay_and_the_note_on_from_the_environment(self):
        seen = {}

        def fake_serve(catalog, **kwargs):
            seen["catalog"], seen["kwargs"] = catalog, kwargs

        env = {"OREILLY_GATEWAY_URL": "http://gw", "OREILLY_PER_PERSON": "true", "OREILLY_ACCESS_NOTE": "N."}
        original = server.serve
        server.serve = fake_serve
        try:
            with unittest.mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(0, server.main())
            self.assertEqual("N.", seen["kwargs"]["note"])
            self.assertEqual({"conversationId": "c"},
                             seen["catalog"].scoped({"conversationId": "c"})._context)
            with unittest.mock.patch.dict(os.environ, {"OREILLY_GATEWAY_URL": "http://gw"}, clear=True):
                self.assertEqual(0, server.main())
            self.assertEqual("", seen["kwargs"]["note"])
            self.assertEqual({}, seen["catalog"].scoped({"conversationId": "c"})._context)
        finally:
            server.serve = original


class ServerNamedCatalogTest(unittest.TestCase):
    """Every gateway call names the O'Reilly MCPServer it is for.

    A second server offering the same tool gets none of them.
    """

    def search(self, catalog):
        catalog.search({"query": "x"})

    def test_a_named_server_rides_on_every_call(self):
        opener = RecordingOpener()
        self.search(server.GatewayCatalog("http://gw", opener=opener, server="oreilly-person-mcp"))
        self.assertEqual("oreilly-person-mcp", opener.bodies[0]["server"])

    def test_the_name_survives_a_scoped_catalog(self):
        opener = RecordingOpener()
        catalog = server.GatewayCatalog("http://gw", opener=opener, relay=True, server="oreilly-person-mcp")
        self.search(catalog.scoped({"conversationId": "c", "principalId": "p"}))
        self.assertEqual("oreilly-person-mcp", opener.bodies[0]["server"])
        self.assertEqual({"conversationId": "c", "principalId": "p"}, opener.bodies[0]["_meta"])

    def test_no_name_sends_no_server_field(self):
        opener = RecordingOpener()
        self.search(server.GatewayCatalog("http://gw", opener=opener))
        self.assertNotIn("server", opener.bodies[0])

    def test_main_names_the_server_from_the_environment(self):
        seen = {}
        original = server.serve
        server.serve = lambda catalog, **kwargs: seen.update(catalog=catalog)
        try:
            env = {"OREILLY_GATEWAY_URL": "http://gw", "OREILLY_GATEWAY_SERVER": "oreilly-mcp"}
            with unittest.mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(0, server.main())
            self.assertEqual("oreilly-mcp", seen["catalog"]._server)
        finally:
            server.serve = original


class CallerTokenTest(unittest.TestCase):
    """The server's caller token for the gateway, and the gateway's refusals."""

    CANARY = "caller-token-canary-py"

    def setUp(self):
        Gateway.status, Gateway.reply, Gateway.seen = 200, None, {}
        self.httpd = HTTPServer(("127.0.0.1", 0), Gateway)
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.httpd.server_port}"
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = os.path.join(folder.name, "token")

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()

    def write(self, content):
        with open(self.path, "w", encoding="utf-8") as f:
            f.write(content)

    def catalog(self, path=None, **kwargs):
        return server.GatewayCatalog(self.url, token_file=self.path if path is None else path, **kwargs)

    def refused(self, catalog):
        with self.assertRaises(server.CatalogError) as raised:
            catalog.search({"query": "x"})
        return raised.exception

    def test_the_token_is_sent_and_read_again_for_each_request(self):
        catalog = self.catalog(relay=True).scoped({"conversationId": "c"})
        for token in ("first-token", "renewed-token"):
            self.write(token + "\n")
            catalog.search({"query": "x"})
            self.assertEqual(f"Bearer {token}", Gateway.seen["headers"]["Authorization"])

    def test_the_token_is_never_written_out(self):
        self.write(self.CANARY)
        call = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": {"name": "find_title", "arguments": {"title": "x"}}}
        for status in (200, 403, 500):
            Gateway.status = status
            out = io.StringIO()
            with contextlib.redirect_stderr(io.StringIO()) as err:
                server.serve(self.catalog(), stdin=io.StringIO(json.dumps(call) + "\n"), stdout=out)
            self.assertEqual(f"Bearer {self.CANARY}", Gateway.seen["headers"]["Authorization"])
            self.assertNotIn(self.CANARY, out.getvalue() + err.getvalue())

    def test_no_token_file_sends_no_header(self):
        self.catalog(path="").search({"query": "x"})
        self.assertNotIn("Authorization", Gateway.seen["headers"])

    def test_the_token_does_not_follow_a_redirect(self):
        self.write(self.CANARY)
        opener = RecordingOpener()
        seen = []

        def recording(request, timeout):
            seen.append(request)
            return opener(request, timeout)

        server.GatewayCatalog("http://gw", opener=recording, token_file=self.path).search({"query": "x"})
        self.assertNotIn("Authorization", seen[0].headers)
        self.assertEqual(f"Bearer {self.CANARY}", seen[0].unredirected_hdrs["Authorization"])

    def test_an_unusable_token_file_sends_nothing_and_names_neither_token_nor_path(self):
        for content in (None, "\n", self.CANARY + "\nmore"):
            if content is not None:
                self.write(content)
            said = str(self.refused(self.catalog()))
            self.assertIn("could not read its identity", said)
            self.assertNotIn(self.CANARY, said)
            self.assertNotIn(self.path, said)
            self.assertEqual({}, Gateway.seen)

    def test_a_gateway_refusal_is_told_apart_from_an_entitlement_refusal(self):
        who = "system:serviceaccount:n:search-mcp-caller"
        cases = (
            (403, f"refused: {who} is not a caller of this gateway; an agent runs as its crew's agent account",
             "not allowed to use its tool gateway"),
            (403, f"refused: {who} is the namespace's default account, which is never a caller",
             "not allowed to use its tool gateway"),
            (403, f"refused: tool t of server s is not in the tool list of {who}", "to use this O'Reilly tool"),
            (403, "refused: tool t was called with a discussion folder of another namespace or crew",
             "reach this discussion's data"),
            (403, "refused: something new", "refused the search service's request"),
            (401, "refused: the request carries no ServiceAccount token", "did not accept the search service"),
        )
        for status, said, want in cases:
            Gateway.status, Gateway.reply = status, {"error": said}
            error = self.refused(self.catalog(path=""))
            self.assertNotIsInstance(error, server.EntitlementError, said)
            self.assertIn(want, str(error))
            for word in ("agent", "Moot", "crew", who):
                self.assertNotIn(word, str(error))

    def test_a_refused_call_is_made_once(self):
        calls = []

        def counting(request, timeout):
            calls.append(request.full_url)
            return urllib.request.urlopen(request, timeout=timeout)

        Gateway.status, Gateway.reply = 403, {"error": "refused: something new"}
        self.refused(self.catalog(path="", opener=counting))
        self.assertEqual(1, len(calls))

    def test_a_refused_expert_call_says_it_is_the_gateway(self):
        Gateway.status = 403
        Gateway.reply = {"error": "refused: tool t of server s is not in the tool list of x"}
        result = ask(self.catalog(path=""), "get_citation", {"product_id": "1", "offset": 0})["result"]
        self.assertTrue(result["isError"])
        self.assertIn("Expert tools could not answer: the tool gateway does not allow", result["content"][0]["text"])

    def test_a_403_the_gateway_did_not_write_stays_an_entitlement_error(self):
        for reply in ({"error": "forbidden"}, {"error": 7}, ["no"]):
            Gateway.status, Gateway.reply = 403, reply
            self.assertIsInstance(self.refused(self.catalog(path="")), server.EntitlementError)

    def test_main_reads_the_token_path_and_says_once_when_it_is_unset(self):
        seen = {}
        original = server.serve
        server.serve = lambda catalog, **kwargs: seen.update(catalog=catalog)
        self.addCleanup(setattr, server, "serve", original)
        env = {"OREILLY_GATEWAY_URL": "http://gw", server.TOKEN_FILE_VAR: self.path}
        for variables, lines in ((env, 0), ({"OREILLY_GATEWAY_URL": "http://gw"}, 1)):
            with unittest.mock.patch.dict(os.environ, variables, clear=True), \
                    contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(0, server.main())
            self.assertEqual(lines, err.getvalue().count(f"{server.TOKEN_FILE_VAR} is not set"))
            self.assertEqual(variables.get(server.TOKEN_FILE_VAR, ""), seen["catalog"]._token_file)


class RefusalParityTest(unittest.TestCase):
    """The Python and Go servers tell the person the same thing when the gateway refuses them."""

    @classmethod
    def setUpClass(cls):
        path = os.path.join(os.path.dirname(__file__), "..", "search-server-go", "internal", "server",
                            "gatewaycaller.go")
        with open(path, encoding="utf-8") as f:
            # Join the string literals Go concatenates over several lines.
            cls.go = re.sub(r'"\s*\+\s*"', "", f.read())

    def reason(self, status, said):
        return str(server.status_error(status, said)).removesuffix(server.REFUSAL_ADVICE)

    def test_the_markers_and_their_reasons_match_in_order(self):
        go = re.findall(r'\{"([^"]*)", "([^"]*)"\}', self.go)
        self.assertEqual(list(server.GATEWAY_REFUSALS), go)

    def test_the_prefix_and_the_advice_match(self):
        self.assertIn(f'refusalPrefix = "{server.REFUSAL_PREFIX}"', self.go)
        self.assertIn(f'refusalAdvice = "{server.REFUSAL_ADVICE}"', self.go)

    def test_the_reasons_outside_the_table_match(self):
        for status in (401, 403):
            self.assertIn(f'return "{self.reason(status, "refused: other")}"', self.go)
        with self.assertRaises(server.CatalogError) as raised:
            server.caller_token(os.devnull)
        unreadable = str(raised.exception).removesuffix(server.REFUSAL_ADVICE)
        self.assertIn(f'"{unreadable}%s"', self.go)


class DescriptionParityTest(unittest.TestCase):
    """The Python and Go servers list the same tools in the same words: the agents read these descriptions."""

    @classmethod
    def setUpClass(cls):
        path = os.path.join(os.path.dirname(__file__), "..", "search-server-go", "internal", "server", "tools.json")
        with open(path, encoding="utf-8") as f:
            cls.go = json.load(f)

    def test_the_five_searches_match(self):
        python = [(t["name"], t["description"], t["argument"], t["argument_description"]) for t in server.TOOLS]
        go = [(t["name"], t["description"], t["argument"], t["argumentDescription"]) for t in self.go["search"]]
        self.assertEqual(python, go)

    def test_the_expert_tools_match(self):
        python = [(t["name"], t["description"]) for t in server.EXPERT_TOOLS]
        go = [(t["name"], t["description"]) for t in self.go["expert"]]
        self.assertEqual(python, go)

    def test_the_refusal_matches(self):
        self.assertEqual(server.NO_EXPERT_ACCESS, self.go["noExpertAccess"])

    def test_the_reconnect_message_and_its_trigger_match(self):
        self.assertEqual(server.RECONNECT_ACCOUNT, self.go["reconnectAccount"])
        self.assertEqual(server.SIGN_IN_PATTERN, self.go["signInPattern"])

    def test_the_sign_in_without_the_tool_message_and_its_trigger_match(self):
        self.assertEqual(server.NO_EXPERT_SIGN_IN, self.go["noExpertSignIn"])
        self.assertEqual(server.SIGN_IN_LACKS_TOOL_PATTERN, self.go["signInLacksToolPattern"])



if __name__ == "__main__":
    unittest.main()
