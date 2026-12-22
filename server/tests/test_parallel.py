"""Conversations at work at the same time, and a restart in the middle: what the first step of the project promises."""

from .conftest import Harness

NAMES = ("a", "b", "c")


async def hold(suba: Harness, *names: str) -> None:
    """A slow conversation for each name, all of them at work."""
    calls = len(suba.calls())
    for name in names:
        suba.app.say(f"HOLD {name}", conversation=name)
    await suba.works(calls + len(names))


async def test_slow_conversations_advance_together_and_end_in_any_order(suba: Harness) -> None:
    await suba.start()
    await hold(suba, *NAMES)
    answers = {name: suba.app.answers(name)[0]["id"] for name in NAMES}
    # All three show their work while none has ended.
    await suba.until(lambda: all(len(suba.app.live.get(id, {})) >= 2 for id in answers.values()))
    assert [suba.app.answers(name)[0]["status"] for name in NAMES] == ["running"] * 3
    for name in ("b", "c", "a"):
        suba.release(name)
        assert (await suba.ends(conversation=name))["text"] == f"HELD {name}"
    ends = {name: suba.app.answers(name)[0]["ended_at"] for name in NAMES}
    assert sorted(NAMES, key=ends.__getitem__) == ["b", "c", "a"]


async def test_stopping_one_leaves_the_others_alone(suba: Harness) -> None:
    await suba.start()
    await hold(suba, *NAMES)
    await suba.until(lambda: suba.app.live.get(suba.app.answers("b")[0]["id"]))
    process = suba.engine._turns[suba.app.answers("b")[0]["id"]].turn.run.process
    await suba.service.stop("b")
    assert process is not None and process.returncode is not None
    stopped = await suba.ends("stopped", conversation="b")
    assert stopped["text"] == "" and stopped["failure"] is None
    assert [suba.app.answers(name)[0]["status"] for name in ("a", "c")] == ["running"] * 2
    for name in ("a", "c"):
        suba.release(name)
        assert (await suba.ends(conversation=name))["text"] == f"HELD {name}"
    assert len(suba.calls()) == 3


async def test_a_restart_runs_what_waited_and_asks_about_what_had_begun(suba: Harness) -> None:
    suba.configure(parallel=2)
    await suba.start()
    await hold(suba, "a", "b")
    for name in ("c", "d"):
        suba.app.say(f"hello {name}", conversation=name)
    await suba.until(lambda: suba.app.messages("d"))
    assert not suba.app.answers("c") and suba.app.messages("c")[0]["status"] == "queued"
    await suba.restart()
    for name in ("c", "d"):
        assert (await suba.ends(conversation=name))["text"] == f"ECHO hello {name}"
    for name in ("a", "b"):
        cut = await suba.ends("interrupted", conversation=name)
        assert cut["ended_at"] and cut["actions"] == 1
    assert len(suba.calls()) == 4  # nothing that had begun started again by itself
    suba.service.resume(suba.app.answers("a")[0]["id"])
    await suba.works(5)
    resumed = suba.calls()[-1]
    assert resumed["session"] and "Check what is already done" in resumed["prompt"]
    await suba.ends(conversation="a")
    assert [answer["status"] for answer in suba.app.answers("a")] == ["interrupted", "done"]
    assert suba.app.answers("b")[0]["status"] == "interrupted"


async def test_a_crash_leaves_the_same_choice(suba: Harness) -> None:
    await suba.start()
    await suba.exchange("hello")
    answer = suba.app.answers()[0]["id"]
    suba.store._db.execute("UPDATE messages SET status = 'running', finished = NULL WHERE id = ?", (answer,))
    await suba.restart()
    await suba.until(lambda: suba.app.answers()[0]["status"] == "interrupted")
    assert suba.app.answers()[0]["id"] == answer
    assert len(suba.calls()) == 1


async def test_only_so_many_work_at_once(suba: Harness) -> None:
    suba.configure(parallel=2)
    await suba.start()
    await hold(suba, "a", "b")
    suba.app.say("HOLD c", conversation="c")
    suba.app.say("and this", conversation="c")
    await suba.until(lambda: len(suba.app.messages("c")) == 2)
    assert len(suba.calls()) == 2
    suba.release("a")
    await suba.works(3)
    assert "Several messages" in suba.calls()[-1]["prompt"]  # both waited, and make a single turn
    assert suba.app.answers("b")[0]["status"] == "running"
    suba.release("b")
    await suba.ends(conversation="b")


async def test_a_conversation_stopped_before_its_turn_starts_nothing(suba: Harness) -> None:
    suba.configure(parallel=1)
    await suba.start()
    await hold(suba, "a")
    suba.app.say("first", conversation="b")
    await suba.service.stop("b")
    suba.release("a")
    await suba.ends(conversation="a")
    await suba.until(lambda: not suba.engine.workers)
    assert suba.app.messages("b")[0]["status"] == "stopped" and len(suba.calls()) == 1
    assert await suba.exchange("second", conversation="b") == "ECHO second"
    assert "User: first" in suba.calls()[-1]["prompt"]


async def test_deleting_a_conversation_at_work(suba: Harness) -> None:
    await suba.start()
    await hold(suba, "a", "b")
    await suba.until(lambda: suba.app.live.get(suba.app.answers("a")[0]["id"]))
    await suba.service.delete("a")
    await suba.until(lambda: "a" not in suba.app.rows["conversations"])
    assert not suba.app.messages("a") and suba.store.conversation("a") is None
    assert suba.app.answers("b")[0]["status"] == "running"
    transcripts = suba.home / ".claude" / "projects" / "folder"
    await suba.until(lambda: len(list(transcripts.iterdir())) == 1 and not suba.store.expired())
    suba.release("b")
    await suba.ends(conversation="b")


async def test_a_change_made_by_a_parallel_turn_is_not_taken_for_known(suba: Harness) -> None:
    """The defect of subpilot: at the end of a turn, everything on the disk was marked as read."""
    await suba.start()
    memory = suba.paths.workspace / "MEMORY.md"
    await hold(suba, "a")
    assert await suba.exchange(f"WRITE {memory} The server is called Nova", conversation="b") == f"WROTE {memory}"
    suba.release("a")
    await suba.ends(conversation="a")
    await suba.exchange("next", conversation="a")
    assert "The server is called Nova" in suba.calls()[-1]["prompt"]
    # Alone, an agent is not told about its own change.
    await suba.exchange(f"WRITE {memory} The server is called Vega", conversation="a")
    await suba.exchange("again", conversation="a")
    assert "Vega" not in suba.calls()[-1]["prompt"]


async def test_an_update_waits_for_the_turns_and_holds_the_next_ones(suba: Harness) -> None:
    await suba.start()
    await hold(suba, "a")
    order: list[str] = []

    async def update() -> None:
        async with suba.engine.updating("claude"):
            order.append("updated")
            assert suba.app.answers("a")[0]["status"] == "done" and len(suba.calls()) == 1

    suba.engine.spawn(update())
    await suba.until(lambda: not suba.engine._gates["claude"]._open.is_set())
    suba.app.say("hello", conversation="b")
    async with suba.engine.updating("codex"):  # another one is not concerned
        pass
    assert order == [] and suba.app.answers("a")[0]["status"] == "running"
    suba.release("a")
    assert (await suba.ends(conversation="b"))["text"] == "ECHO hello"
    assert order == ["updated"]
