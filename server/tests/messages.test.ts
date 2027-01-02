import { test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { incoming, checkConsist } from "../src/messages.ts";

test("only the two verified formations with complete poses can be claimed", () => {
    for (const [count, base, step] of [[8, 40600, 2483], [4, 42200, 1577]]) {
        const claim = incoming.parse({ type: "train.claim", requestId: randomUUID(), spawnId: randomUUID(),
            formation: Array.from({ length: count }, (_, index) => ({ vehicleId: base + index + 1, reverse: index === count - 1 })),
            seatCarIndex: count, poseSeq: "1", speedMps: 0,
            poses: Array.from({ length: count }, (_, index) => [-index * step,0,0,0,0,0]) });
        assert.equal(claim.type, "train.claim");
        assert(checkConsist(claim, count));
        assert(!checkConsist({ ...claim, poses: claim.poses.slice(1) }, count));
        assert(!checkConsist({ ...claim, formation: claim.formation.toReversed() }, count));
        assert(!incoming.safeParse({ ...claim, ownerUserId: "77" }).success);
        assert(!incoming.safeParse({ ...claim, poses: [[Infinity,1,1,0,0,0]] }).success);
        assert(!incoming.safeParse({ ...claim, path: "/Test/Asset" }).success);
    }
});