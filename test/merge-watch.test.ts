import { describe, expect, it } from "vitest";
import type { Notification } from "../src/format.ts";
import { createLogger } from "../src/log.ts";
import { watchMerges } from "../src/merge-watch.ts";
import { openStore } from "../src/store.ts";
import { ME, mr, snapshot } from "./builders.ts";

function watcher() {
  const store = openStore(":memory:");
  const notifications: Notification[] = [];
  const deps = {
    store,
    log: createLogger({ write: () => undefined }),
    notifier: {
      notify: (n: Notification) => {
        notifications.push(n);
        return Promise.resolve();
      },
    },
  };
  const poll = (...statuses: (string | null)[]) =>
    watchMerges(
      deps,
      snapshot({
        authored: statuses.map((mergeStatus, i) => mr(i + 1, { author: ME, mergeStatus })),
      }),
    );
  return { store, notifications, poll };
}

describe("watchMerges", () => {
  it("only records an MR it sees for the first time", async () => {
    const { notifications, poll, store } = watcher();
    await poll("MERGEABLE", "CONFLICT");
    expect(notifications).toEqual([]);
    expect([...store.mergeMarks()]).toEqual([
      ["g/p!1", "MERGEABLE"],
      ["g/p!2", "CONFLICT"],
    ]);
  });

  it("tells the Owner once when an MR becomes ready, also after GitLab checked again", async () => {
    const { notifications, poll } = watcher();
    await poll("NOT_APPROVED");
    await poll("CHECKING");
    await poll("MERGEABLE");
    await poll("UNCHECKED");
    await poll("MERGEABLE");
    await poll(null);
    await poll("MERGEABLE");
    expect(notifications.map((n) => n.title)).toEqual(["🎉 Siap di-merge: MR 1"]);
    expect(notifications[0]?.url).toBe("https://gitlab.example/g/p/-/merge_requests/1");
  });

  it("names what blocks an MR, and stays quiet for what others or the pipeline must clear", async () => {
    const { notifications, poll } = watcher();
    await poll("MERGEABLE", "MERGEABLE", "MERGEABLE");
    await poll("CONFLICT", "NEED_REBASE", "CI_STILL_RUNNING");
    expect(notifications.map((n) => n.body)).toEqual([
      "!1 · ada konflik dengan branch tujuan",
      "!2 · perlu di-rebase",
    ]);
  });

  it("forgets an MR that is no longer open", async () => {
    const { poll, store } = watcher();
    await poll("MERGEABLE", "CONFLICT");
    await poll("MERGEABLE");
    expect([...store.mergeMarks().keys()]).toEqual(["g/p!1"]);
  });
});
