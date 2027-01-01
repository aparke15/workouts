/// A set plan holds the goals the app works out and the goal someone set by hand
/// (`override`), which has a time of its own (`overrideAt`). Working goals out
/// again makes the whole row newer without anyone choosing a goal, so two
/// versions of a set plan are merged: the goal from whoever chose last,
/// everything else from the version that wins. See docs/adr/0012.
///
/// The web app merges the same way (src/domain/goalMerge.ts), and so does the
/// database (push_records in supabase/schema.sql).
/// fixtures/replication/goal-merge.json has the cases all three are tested with.
public enum GoalMerge {
    /// When someone last set or cleared the goal by hand, or 0 if nobody has
    /// since goals got a time.
    public static func time(_ plan: RecordValue) -> Double { plan["overrideAt"].number ?? 0 }

    /// The time of a goal chosen at `at` in place of the ones in `plans`:
    /// later than all of them, even on a slow clock.
    public static func chosen(at: Int64, over plans: RecordValue...) -> RecordValue {
        .numeric(plans.reduce(Double(at)) { max($0, time($1) + 1) })
    }

    /// Whether two versions have the same goal set by hand, or both have none.
    public static func sameGoal(_ a: RecordValue, _ b: RecordValue) -> Bool {
        let one = a["override"], two = b["override"]
        guard one != .null, two != .null else { return one == two }
        return ["weight", "reps", "time", "propagate"].allSatisfy { key in
            let x = one.fields?[key], y = two.fields?[key]
            // 80 and 80.0 are the same weight.
            if let x = x?.number, let y = y?.number { return x == y }
            return x == y
        }
    }

    /// Two versions of one set plan as one. `base` is the version that wins as
    /// a whole (the newer). It comes back as it is when it has the later goal
    /// too. A merged one is dated after both, so it replaces them everywhere.
    public static func merge(_ base: RecordValue, _ other: RecordValue) -> RecordValue {
        guard base.live, other.live, var fields = base.fields else { return base }
        let at = time(base), theirs = time(other)
        // A goal chosen before the set was removed and planned again stays behind.
        guard other["createdAt"] == base["createdAt"]
                || base["createdAt"].number.map({ theirs > $0 }) == true else { return base }
        let theirsIsLater = theirs > at
        // An app from before goal times changed the goal and kept the time it found.
        let changedWithoutTime = theirs == at && at > 0 && !sameGoal(base, other)
        guard theirsIsLater || changedWithoutTime else { return base }
        let newest = max(base["updatedAt"].number ?? 0, other["updatedAt"].number ?? 0)
        let goal = theirsIsLater ? other["override"] : base["override"]
        fields["override"] = goal == .null ? nil : goal
        fields["overrideAt"] = .numeric(theirsIsLater ? theirs : max(newest, at + 1))
        fields["updatedAt"] = .numeric(newest + 1)
        return .object(fields)
    }

    /// For each set (exercise, week, set number) where someone set or cleared
    /// the goal by hand, the plan with the choice made last. A program can have
    /// several live plans for one set, from phones that were offline, but a copy
    /// has one. A tie goes to the newer row, then to the later ID. The source
    /// itself doesn't go by the choice: it lists them all, and planning it again
    /// keeps the first ID. The web picks the same way (choicePerSet in
    /// goalMerge.ts): fixtures/replication/copied-goals.json has the cases.
    public static func choicePerSet(_ plans: [RecordValue]) -> [RecordValue] {
        func order(_ plan: RecordValue) -> (Double, Double, RecordKey) {
            (time(plan), plan["updatedAt"].number ?? 0, plan.id)
        }
        var kept = [RecordValue](), index = [[RecordValue]: Int]()
        for plan in plans where plan["override"].fields != nil || time(plan) != 0 {
            let set = [plan["exerciseId"], .numeric(plan["week"].number ?? 0), .numeric(plan["setNumber"].number ?? 0)]
            if let i = index[set] {
                if order(kept[i]) < order(plan) { kept[i] = plan }
            } else {
                index[set] = kept.count
                kept.append(plan)
            }
        }
        return kept
    }

    /// `picked` over `other`, as someone decided at `at`: newer than both, and
    /// a choice of goal if the goals differ.
    public static func pick(_ picked: RecordValue, over other: RecordValue, at: Int64) -> RecordValue {
        guard var fields = picked.fields else { return picked }
        let chosenAt = sameGoal(picked, other)
            ? RecordValue.numeric(max(time(picked), time(other))) : chosen(at: at, over: picked, other)
        if chosenAt != 0 { fields["overrideAt"] = chosenAt }
        fields["updatedAt"] = .numeric([picked, other].reduce(Double(at)) { max($0, ($1["updatedAt"].number ?? 0) + 1) })
        return .object(fields)
    }

    /// Two versions of one record as one. `base` wins, whole for every kind
    /// but a set plan.
    public static func versions(_ kind: RecordKind?, base: RecordValue, other: RecordValue) -> RecordValue {
        kind == .setPlans ? merge(base, other) : base
    }

    /// What to keep of a record the server didn't take as sent: its answer,
    /// unless that dropped a later choice of ours. Only a database that doesn't
    /// merge yet does that, and the choice is put back to go up again. One that
    /// merges has already taken our goal if it was the later one. With a clock
    /// far ahead it gave the goal its own time: ours is then past even the
    /// answer's `updatedAt`, and sending it again would never end.
    public static func answer(_ kind: RecordKind, _ answer: RecordValue, sent: RecordValue) -> RecordValue {
        guard kind == .setPlans else { return answer }
        let clamped = sameGoal(answer, sent) && time(answer) > 0 && time(sent) > (answer["updatedAt"].number ?? 0)
        return clamped ? answer : merge(answer, sent)
    }
}
