import { test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { incoming, checkConsist } from "../src/messages.ts";

test("match complete captured formations, including reversed BR440 coach and repeated ICE 1 coach", () => {
    for (const [count, base, step] of [[8, 40600, 2483], [4, 42200, 1577], [4, 44000, 1640], [11, 40100, 2640]]) {
        const claim = incoming.parse({ type: "train.claim", requestId: randomUUID(), spawnId: randomUUID(),
            formation: Array.from({ length: count }, (_, index) => ({
                vehicleId: count === 11 && [3,4].includes(index) ? 40102 : base + index + 1,
                reverse: index === count - 1 || (base === 44000 && index === 2) })),
            seatCarIndex: count, poseSeq: "1", speedMps: 0,
            poses: Array.from({ length: count }, (_, index) => [-index * step,0,0,0,0,0]) });
        assert.equal(claim.type, "train.claim");
        assert(checkConsist(claim, count));
        assert(!checkConsist({ ...claim, poses: claim.poses.slice(1) }, count));
        assert(!checkConsist({ ...claim, formation: claim.formation.toReversed() }, count));
        const changed = structuredClone(claim);
        changed.formation[2].reverse = !changed.formation[2].reverse;
        assert(!checkConsist(changed, count));
        changed.formation[2] = { vehicleId: base === 44000 ? 42203 : 44003, reverse: true };
        assert(!checkConsist(changed, count));
        assert(!incoming.safeParse({ ...claim, ownerUserId: "77" }).success);
        assert(!incoming.safeParse({ ...claim, poses: [[Infinity,1,1,0,0,0]] }).success);
        assert(!incoming.safeParse({ ...claim, path: "/Test/Asset" }).success);
    }
});