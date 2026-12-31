"""Ports of the drafts code: MailClient.saveDraft / deleteDraft (against a fake Drafts mailbox,
with failures injected) and DraftKeeper (one step at a time per draft, in order; moving a draft
between accounts). The save-and-reopen round trip is in attachments_test.py, next to the
MIME rendering and parsing ports."""
import asyncio

class ServerError(Exception): pass

# ---------------- a fake account: one Drafts mailbox ----------------
class FakeAccount:
    def __init__(self, name):
        self.name, self.next_uid, self.drafts = name, 1, {}   # uid -> (message_id, text, flags)
        self.fail_append = False; self.fail_remove = False; self.log = []
    async def search(self, message_id):
        await asyncio.sleep(0.001); self.log.append(f"SEARCH {message_id}")
        return [u for u, (mid, _, _) in self.drafts.items() if mid == message_id]
    async def append(self, message_id, text, flags):
        await asyncio.sleep(0.003)
        if self.fail_append: raise ServerError("NO [OVERQUOTA]")
        self.drafts[self.next_uid] = (message_id, text, flags); self.log.append(f"APPEND {text}")
        self.next_uid += 1
    async def remove(self, uids):
        await asyncio.sleep(0.001)
        if self.fail_remove: raise ServerError("connection dropped")
        for u in uids: self.drafts.pop(u, None)
        self.log.append(f"REMOVE {uids}")
    def texts(self, mid=None): return [t for (m, t, _) in self.drafts.values() if mid is None or m == mid]

# ---------------- port of MailClient.saveDraft / deleteDraft ----------------
async def save_draft(account, text, message_id):
    older = await account.search(message_id)
    await account.append(message_id, text, ["\\Seen", "\\Draft"])
    if older: await account.remove(older)

async def delete_draft(account, message_id):
    saved = await account.search(message_id)
    if saved: await account.remove(saved)

# ---------------- port of DraftKeeper ----------------
class DraftKeeper:
    def __init__(self, accounts): self.accounts, self.last_step, self.saved_in = accounts, {}, {}
    async def save(self, draft):
        mid, acct = draft["mid"], draft["account"]
        text = draft["text"]                                   # rendered when save is called
        async def step():
            await save_draft(self.accounts[acct], text, mid)
            previous = self.saved_in.get(mid); self.saved_in[mid] = acct
            if previous is not None and previous != acct:
                try: await delete_draft(self.accounts[previous], mid)
                except Exception: pass
        await self.queue(mid, step)
    async def delete(self, draft):
        mid = draft["mid"]
        async def step():
            previous = self.saved_in.get(mid); self.saved_in[mid] = None
            ids = [draft["account"]] + ([previous] if previous is not None and previous != draft["account"] else [])
            for a in ids: await delete_draft(self.accounts[a], mid)
        await self.queue(mid, step)
    async def queue(self, mid, step):
        previous = self.last_step.get(mid)
        async def run():
            if previous is not None: await previous
            try: await step(); return None
            except Exception as e: return e
        task = asyncio.ensure_future(run())
        self.last_step[mid] = task
        error = await task
        if error: raise error

async def main():
    work, home = FakeAccount("work"), FakeAccount("home")
    keeper = DraftKeeper({"work": work, "home": home})
    d = {"mid": "<a1@x>", "account": "work", "text": "v1"}

    # 1. saving twice leaves exactly one copy, the newest
    await keeper.save(d); await keeper.save({**d, "text": "v2"})
    assert work.texts() == ["v2"], work.texts()
    print("1 ok: each save replaces the last; one copy in Drafts")

    # 2. other drafts in the folder are untouched
    await keeper.save({"mid": "<b2@x>", "account": "work", "text": "other"})
    await keeper.save({**d, "text": "v3"})
    assert sorted(work.texts()) == ["other", "v3"]
    print("2 ok: other drafts aren't touched")

    # 3. a failed save keeps the previous copy (new copy goes in before old ones come out)
    work.fail_append = True
    try: await keeper.save({**d, "text": "v4"}); assert False
    except ServerError: pass
    work.fail_append = False
    assert work.texts("<a1@x>") == ["v3"]
    print("3 ok: a failed save never loses the saved copy")

    # 4. if removing the old copy fails, the next save cleans up both
    work.fail_remove = True
    try: await keeper.save({**d, "text": "v5"}); assert False
    except ServerError: pass
    assert sorted(work.texts("<a1@x>")) == ["v3", "v5"]
    work.fail_remove = False
    await keeper.save({**d, "text": "v6"})
    assert work.texts("<a1@x>") == ["v6"]
    print("4 ok: a leftover copy is cleared by the next save")

    # 5. saves fired in quick succession (autosave + ⌘S + Send) run in order; the last one wins
    await asyncio.gather(*(keeper.save({**d, "text": f"burst{i}"}) for i in range(5)))
    assert work.texts("<a1@x>") == ["burst4"], work.texts("<a1@x>")
    print("5 ok: rapid saves run one at a time, in order")

    # 6. send: save before the countdown, delete after delivery. Even if the save is still under
    #    way when the delete is asked for, the delete waits, so nothing is left behind.
    sent = {"mid": "<s3@x>", "account": "work", "text": "final"}
    save = asyncio.ensure_future(keeper.save(sent))
    await asyncio.sleep(0)                       # save has started, not finished
    await keeper.delete(sent); await save
    assert work.texts("<s3@x>") == []
    print("6 ok: a delete after sending waits for the save; the sent message doesn't linger in Drafts")

    # 7. changing From: to another account moves the draft
    moving = {"mid": "<m4@x>", "account": "work", "text": "hi"}
    await keeper.save(moving)
    await keeper.save({**moving, "account": "home", "text": "hi from home"})
    assert work.texts("<m4@x>") == [] and home.texts("<m4@x>") == ["hi from home"]
    print("7 ok: switching From: moves the draft to the other account's Drafts")

    # 8. Don't Save after moving deletes from both (and from neither twice)
    await keeper.delete({**moving, "account": "home"})
    assert work.texts("<m4@x>") == [] and home.texts("<m4@x>") == []
    print("8 ok: Don't Save removes every copy")

    # 9. deleting a draft that was never saved is harmless
    await keeper.delete({"mid": "<never@x>", "account": "work", "text": ""})
    print("9 ok: deleting an unsaved draft does nothing")

    # 10. a reopened draft (saved in an earlier session, keeper knows nothing) is replaced, not duplicated
    fresh_keeper = DraftKeeper({"work": work, "home": home})
    await fresh_keeper.save({"mid": "<b2@x>", "account": "work", "text": "other, edited"})
    assert work.texts("<b2@x>") == ["other, edited"]
    print("10 ok: reopened drafts from an earlier session are replaced in place")

asyncio.run(main())
print("all draft scenarios passed")

# ---------------- port of the "forwarding unread" decision (ContentView + ComposeView) ----------------
class Window:                                    # read-to-end is kept per account, by Message-ID
    def __init__(self): self.account, self.read = "A", {"A": set(), "B": set()}
    def mark_read_to_end(self, message_id):
        if message_id.strip(): self.read[self.account].add(message_id.strip())
    def forward_is_unread(self, message_id):         # the open message, or the highlighted one parsed
        return message_id.strip() not in self.read[self.account] or not message_id.strip()

def next_warning(forwards_unread, warn_setting, skipped, too_big=False, mentions=False):
    if forwards_unread and warn_setting and 2 not in skipped: return "forwardingUnread"
    if too_big and 0 not in skipped: return "tooBig"
    if mentions and 1 not in skipped: return "forgottenAttachment"
    return None

w = Window()
assert w.forward_is_unread("<m5@x>")                     # never opened
w.mark_read_to_end("<m5@x>")
assert not w.forward_is_unread("<m5@x>")                 # read: no warning, whichever folder it's in now
assert w.forward_is_unread("")                           # no Message-ID: always asks
w.account = "B"; assert w.forward_is_unread("<m5@x>")     # each account keeps its own
print("11 ok: a forward is 'unread' unless that message (by Message-ID) was scrolled to the end")

assert next_warning(True, True, set()) == "forwardingUnread"
assert next_warning(True, False, set()) is None                  # "Never Ask Me This Again"
assert next_warning(True, True, {2}, too_big=True) == "tooBig"   # Send answered; the next check still runs
assert next_warning(False, True, set(), mentions=True) == "forgottenAttachment"
print("12 ok: the unread check comes first, can be turned off, and doesn't skip the other checks")
print("all forward-check scenarios passed")
