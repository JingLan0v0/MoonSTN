///|
fn task(
  id : String,
  duration : Int32,
  deadline : Int32,
  resource : String?,
) -> @stn.Task {
  {
    id,
    min_duration: duration,
    max_duration: duration,
    release: 0,
    deadline,
    resource,
  }
}

///|
test "resource branching backtracks to the feasible order" {
  let p = @stn.planning_problem(
    [
      task("flexible", 2, 6, Some("machine")),
      task("urgent", 3, 3, Some("machine")),
    ],
    [],
  )
  guard @stn.plan(p) is @stn.Planned(s, stats) else { fail("plan") }
  assert_true(@stn.verify_plan(p, s))
  assert_true(stats.decisions > 0 && stats.pruned > 0)
  assert_true(s[1].finish <= s[0].start)
}

///|
test "resource conflict makes temporally feasible tasks impossible" {
  let p = @stn.planning_problem(
    [task("a", 2, 3, Some("machine")), task("b", 2, 3, Some("machine"))],
    [],
  )
  guard @stn.plan(p) is @stn.Unschedulable(stats) else { fail("no plan") }
  assert_eq(stats.nodes, 3)
  assert_eq(stats.pruned, 2)
}

///|
test "planning keeps 0.2.0 schedules, statistics and exact budget thresholds" {
  let p = @stn.planning_problem(
    [task("flexible", 2, 6, Some("r")), task("urgent", 3, 3, Some("r"))],
    [],
  )
  // Five points, eight edges at the root and nine at each child.
  // The first order is pruned and the second order succeeds: 183 + 189 + 189.
  for
    (max_nodes, max_work, reason) in [
      (2, 561, "planning node budget exhausted; no feasibility conclusion"),
      (3, 560, "planning work budget exhausted; no feasibility conclusion"),
    ] {
    let error = try {
      @stn.plan(p, max_nodes~, max_work~) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(error, Some(("limit_exceeded", reason)))
  }
  guard @stn.plan(p, max_nodes=3, max_work=561) is @stn.Planned(s, stats) else {
    fail("expected a plan at the exact budget")
  }
  assert_eq(s, [
    { id: "flexible", start: 3L, finish: 5L, },
    { id: "urgent", start: 0L, finish: 3L, },
  ])
  assert_eq(stats, { nodes: 3, pruned: 1, decisions: 1, charged_work: 561, })
  assert_true(@stn.verify_plan(p, s))
}

///|
test "planning preserves origin offsets on edited timepoint networks" {
  let p = @stn.planning_problem(
    [{ ..task("late", 2, 5, None), release: 3, }, task("early", 1, 1, None)],
    [],
  )
  p.names.push("extra")
  p.rules.push({
    id: "extra-window",
    from: "origin",
    to: "extra",
    lower: Some(10),
    upper: None,
  })
  guard @stn.plan(p, max_nodes=1, max_work=291) is @stn.Planned(shifted, stats) else {
    fail("expected a plan at the exact budget")
  }
  assert_eq(shifted, [
    { id: "late", start: 3L, finish: 5L, },
    { id: "early", start: 0L, finish: 1L, },
  ])
  assert_eq(stats, { nodes: 1, pruned: 0, decisions: 0, charged_work: 291, })
  assert_true(@stn.verify_plan(p, shifted))

  // Disconnect the origin while keeping the two signed span constraints.
  p.rules.clear()
  p.rules.push({
    id: "span0",
    from: "t0s",
    to: "t0f",
    lower: Some(2),
    upper: None,
  })
  p.rules.push({
    id: "span1",
    from: "t1s",
    to: "t1f",
    lower: Some(1),
    upper: None,
  })
  guard @stn.plan(p, max_nodes=1, max_work=242)
    is @stn.Planned(zero_origin, edited_stats) else {
    fail("expected the edited graph to fit at the exact budget")
  }
  assert_eq(zero_origin, [
    { id: "late", start: -2L, finish: 0L, },
    { id: "early", start: -1L, finish: 0L, },
  ])
  assert_eq(edited_stats, {
    nodes: 1,
    pruned: 0,
    decisions: 0,
    charged_work: 242,
  })
}

///|
test "resource conflict order follows task positions after resource edits" {
  let p = @stn.planning_problem(
    [
      task("a", 1, 2, Some("group1")),
      task("b", 1, 2, Some("group2")),
      task("c", 1, 2, Some("group2")),
      task("d", 1, 2, Some("group1")),
    ],
    [],
  )
  let original = p.rules[0]
  p.rules[0] = { ..original, id: "order0_3", }
  let actual = try {
    @stn.plan(p, max_nodes=2, max_work=907) |> ignore
    None
  } catch {
    @stn.StnError(code, message) => Some((code, message))
  }
  assert_eq(
    actual,
    Some(("invalid_input", "invalid or duplicate constraint id")),
  )

  let d = p.tasks[3]
  p.tasks[3] = { ..d, resource: None, }
  guard @stn.plan(p, max_nodes=2, max_work=1824)
    is @stn.Planned(after_edit, stats) else {
    fail("expected one resource decision after the edit")
  }
  assert_eq(stats, { nodes: 2, pruned: 0, decisions: 1, charged_work: 1824, })
  assert_eq((after_edit[1].finish, after_edit[2].start), (1L, 1L))
  assert_true(@stn.verify_plan(p, after_edit))

  p.tasks[3] = d
  p.rules[0] = original
  guard @stn.plan(p, max_nodes=3, max_work=2751)
    is @stn.Planned(restored, restored_stats) else {
    fail("expected the restored model to fit at the exact budget")
  }
  assert_eq(restored_stats, {
    nodes: 3,
    pruned: 0,
    decisions: 2,
    charged_work: 2751,
  })
  assert_eq((restored[2].start, restored[3].start), (1L, 1L))
  assert_true(@stn.verify_plan(p, restored))
}

///|
test "planning restores the parent rule count before a sibling at the cap" {
  let p = @stn.planning_problem(
    [task("flexible", 2, 6, Some("r")), task("urgent", 3, 3, Some("r"))],
    [],
  )
  for i = 0; i < 505; i = i + 1 {
    p.rules.push({
      id: "padding" + i.to_string(),
      from: "origin",
      to: "origin",
      lower: None,
      upper: Some(0),
    })
  }
  // The root and the two siblings use 3213, 3219 and 3219 work units.
  // The first sibling is infeasible and the second requires the reverse order.
  guard @stn.plan(p, max_nodes=3, max_work=9651) is @stn.Planned(s, stats) else {
    fail("expected the second order at the exact budget")
  }
  assert_eq(s, [
    { id: "flexible", start: 3L, finish: 5L, },
    { id: "urgent", start: 0L, finish: 3L, },
  ])
  assert_eq(stats, { nodes: 3, pruned: 1, decisions: 1, charged_work: 9651, })
  assert_true(@stn.verify_plan(p, s))
  assert_eq(p.rules.length(), 511)

  p.rules.push({ ..p.rules[510], id: "last_padding", })
  for
    (max_nodes, max_work, expected) in [
      (2, 3218, "planning work budget exhausted; no feasibility conclusion"),
      (1, 3219, "planning node budget exhausted; no feasibility conclusion"),
      (2, 3219, "require 1..64 timepoints and at most 512 constraints"),
    ] {
    let error = try {
      @stn.plan(p, max_nodes~, max_work~) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(error, Some(("limit_exceeded", expected)))
  }
  p.rules.pop() |> ignore
  guard @stn.plan(p, max_nodes=3, max_work=9651)
    is @stn.Planned(again, again_stats) else {
    fail("expected to reuse the model after restoring the cap")
  }
  assert_eq((again, again_stats), (s, stats))
}

///|
test "planning recompiles readable rules and preserves child validation order" {
  let p = @stn.planning_problem(
    [
      task("a", 1, 3, Some("r")),
      task("independent", 1, 3, None),
      task("b", 1, 3, Some("r")),
      task("c", 1, 3, Some("r")),
    ],
    [],
  )
  let original = p.rules[0]
  // There are three conflicting pairs at the root. The first is (0, 2).
  p.rules[0] = { ..original, id: "order0_2", }
  for
    (max_nodes, expected) in [
      (
        1,
        (
          "limit_exceeded", "planning node budget exhausted; no feasibility conclusion",
        ),
      ),
      (2, ("invalid_input", "invalid or duplicate constraint id")),
    ] {
    let error = try {
      @stn.plan(p, max_nodes~) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(error, Some(expected))
  }
  p.rules[0] = original
  guard @stn.plan(p) is @stn.Planned(s, _) else { fail("expected a plan") }
  assert_true(@stn.verify_plan(p, s))
}

///|
test "planning distinguishes root IDs from repeated ancestor orders" {
  let p = @stn.planning_problem(
    [task("a", 1, 2, Some("r")), task("b", 1, 2, Some("r"))],
    [],
  )
  let original = p.rules.copy()
  // Keep the canonical endpoints at unused positions. The first generated
  // order leaves the positional schedule overlapping and is proposed again.
  p.names[2] = "renamed_finish"
  p.names[3] = "renamed_start"
  p.names.push("t0f")
  p.names.push("t1s")
  let rename = name => {
    match name {
      "t0f" => "renamed_finish"
      "t1s" => "renamed_start"
      _ => name
    }
  }
  for i, rule in original {
    p.rules[i] = { ..rule, from: rename(rule.from), to: rename(rule.to), }
  }
  p.rules[0] = { ..p.rules[0], id: "order0_10", }
  let duplicate = ("invalid_input", "invalid or duplicate constraint id")
  for
    (max_nodes, max_work, expected) in [
      (
        2,
        850,
        (
          "limit_exceeded", "planning node budget exhausted; no feasibility conclusion",
        ),
      ),
      (3, 850, duplicate),
    ] {
    let actual = try {
      @stn.plan(p, max_nodes~, max_work~) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(actual, Some(expected))
  }
  p.rules[0] = { ..p.rules[0], id: "order0_1", }
  let actual = try {
    @stn.plan(p, max_nodes=2, max_work=421) |> ignore
    None
  } catch {
    @stn.StnError(code, message) => Some((code, message))
  }
  assert_eq(actual, Some(duplicate))
  p.names.pop() |> ignore
  p.names.pop() |> ignore
  p.names[2] = "t0f"
  p.names[3] = "t1s"
  for i, rule in original {
    p.rules[i] = rule
  }
  guard @stn.plan(p, max_nodes=2, max_work=372) is @stn.Planned(schedule, _) else {
    fail("expected to reuse the restored model")
  }
  assert_true(@stn.verify_plan(p, schedule))
}

///|
test "planning resolves current timepoint names when compiling a child" {
  let p = @stn.planning_problem(
    [task("a", 1, 2, Some("r")), task("b", 1, 2, Some("r"))],
    [],
  )
  let original = p.rules.copy()
  p.names[2] = "renamed_finish"
  for i, rule in original {
    let from = if rule.from == "t0f" { "renamed_finish" } else { rule.from }
    let to = if rule.to == "t0f" { "renamed_finish" } else { rule.to }
    p.rules[i] = { ..rule, from, to, }
  }
  for
    (max_nodes, expected) in [
      (
        1,
        (
          "limit_exceeded", "planning node budget exhausted; no feasibility conclusion",
        ),
      ),
      (2, ("invalid_input", "unknown timepoint: t0f")),
    ] {
    let error = try {
      @stn.plan(p, max_nodes~) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(error, Some(expected))
  }
  p.names[2] = "t0f"
  for i, rule in original {
    p.rules[i] = rule
  }
  guard @stn.plan(p) is @stn.Planned(schedule, _) else {
    fail("expected a plan")
  }
  assert_true(@stn.verify_plan(p, schedule))
}

///|
test "planning resolves moved timepoints at their current positions" {
  let p = @stn.planning_problem(
    [task("a", 1, 2, Some("r")), task("b", 1, 2, Some("r"))],
    [],
  )
  p.names[1] = "t1s"
  p.names[2] = "t1f"
  p.names[3] = "t0s"
  p.names[4] = "t0f"
  guard @stn.plan(p, max_nodes=2, max_work=372) is @stn.Planned(schedule, stats) else {
    fail("expected a plan at the exact budget")
  }
  assert_eq(schedule, [
    { id: "a", start: 1L, finish: 2L, },
    { id: "b", start: 0L, finish: 1L, },
  ])
  assert_eq(stats, { nodes: 2, pruned: 0, decisions: 1, charged_work: 372, })
  assert_true(@stn.verify_plan(p, schedule))
}

///|
test "planning resolves branch names for positions added after construction" {
  let tasks = Array::makei(24, i => {
    task("task" + i.to_string(), 1, 2, if i == 0 { Some("r") } else { None })
  })
  let p = @stn.planning_problem(tasks, [])
  p.tasks.push(task("appended", 1, 2, Some("r")))
  p.names.push("t24s")
  p.names.push("t24f")
  p.rules.push({
    id: "duration24",
    from: "t24s",
    to: "t24f",
    lower: Some(1),
    upper: Some(1),
  })
  p.rules.push({
    id: "release24",
    from: "origin",
    to: "t24s",
    lower: Some(0),
    upper: None,
  })
  p.rules.push({
    id: "deadline24",
    from: "origin",
    to: "t24f",
    lower: None,
    upper: Some(2),
  })
  guard @stn.plan(p, max_nodes=2, max_work=275958)
    is @stn.Planned(schedule, stats) else {
    fail("expected a plan at the exact budget")
  }
  assert_eq((schedule[0].finish, schedule[24].start), (1L, 1L))
  assert_eq((stats.nodes, stats.charged_work), (2, 275958))
  assert_true(@stn.verify_plan(p, schedule))
}

///|
test "planning exhaustion is error and problem remains reusable" {
  let p = @stn.planning_problem(
    [task("a", 2, 4, Some("r")), task("b", 2, 4, Some("r"))],
    [],
  )
  for nodes in [1, 2] {
    let failed = try {
      @stn.plan(p, max_nodes=nodes) |> ignore
      false
    } catch {
      @stn.StnError(c, _) => c == "limit_exceeded"
    }
    // Two nodes may already find a plan; one must exhaust before resolving the overlap.
    if nodes == 1 {
      assert_true(failed)
    }
  }
  let failed = try {
    @stn.plan(p, max_work=1) |> ignore
    false
  } catch {
    @stn.StnError(c, _) => c == "limit_exceeded"
  }
  assert_true(failed)
  guard @stn.plan(p) is @stn.Planned(s, _) else { fail("reuse") }
  assert_true(@stn.verify_plan(p, s))
}

///|
test "independent verifier rejects forged schedules" {
  let p = @stn.planning_problem(
    [task("a", 2, 4, Some("r")), task("b", 2, 4, Some("r"))],
    [],
  )
  assert_false(
    @stn.verify_plan(p, [
      { id: "a", start: 0L, finish: 2L, },
      { id: "b", start: 1L, finish: 3L, },
    ]),
  )
  assert_false(
    @stn.verify_plan(p, [
      { id: "a", start: 0L, finish: 1L, },
      { id: "b", start: 2L, finish: 4L, },
    ]),
  )
  assert_false(
    @stn.verify_plan(p, [
      { id: "a", start: 0L, finish: 2L, },
      { id: "a", start: 2L, finish: 4L, },
    ]),
  )
  assert_false(
    @stn.verify_plan(p, [
      { id: "a", start: -9223372036854775807L, finish: 2L, },
      { id: "b", start: 2L, finish: 4L, },
    ]),
  )
  assert_true(
    @stn.verify_plan(p, [
      { id: "b", start: 2L, finish: 4L, },
      { id: "a", start: 0L, finish: 2L, },
    ]),
  )
}

///|
test "task snapshot and relation validation" {
  let tasks = [task("a", 1, 5, None), task("b", 1, 5, None)]
  let ds : Array[@stn.Dependency] = [
    { before: "a", after: "b", kind: "FS", min_lag: 1, max_lag: Some(1), },
  ]
  let p = @stn.planning_problem(tasks, ds)
  tasks.clear()
  ds.clear()
  guard @stn.plan(p) is @stn.Planned(s, _) else { fail("plan") }
  assert_true(@stn.verify_plan(p, s))
  assert_false(
    @stn.verify_plan(p, [
      { id: "a", start: 0L, finish: 1L, },
      { id: "b", start: 1L, finish: 2L, },
    ]),
  )
}

///|
test "dependency endpoints use the positions of exact task IDs" {
  let tasks = [
    task("spare", 1, 5, None),
    task("2", 1, 5, None),
    task("constructor", 1, 5, None),
    task("__proto__", 1, 5, None),
    task("10", 1, 5, None),
    task("toString", 1, 5, None),
  ]
  let dependencies : Array[@stn.Dependency] = [
    {
      before: "10",
      after: "__proto__",
      kind: "FS",
      min_lag: 1,
      max_lag: Some(1),
    },
    {
      before: "2",
      after: "constructor",
      kind: "SS",
      min_lag: 1,
      max_lag: Some(1),
    },
  ]
  let p = @stn.planning_problem(tasks, dependencies)
  assert_eq((p.rules[18].from, p.rules[18].to), ("t4f", "t3s"))
  assert_eq((p.rules[19].from, p.rules[19].to), ("t1s", "t2s"))
  guard @stn.plan(p) is @stn.Planned(schedule, _) else {
    fail("expected a plan")
  }
  assert_true(@stn.verify_plan(p, schedule))
}

///|
test "all dependency kinds use the correct named timepoints" {
  let a = task("a", 2, 2, None)
  let b = { ..task("b", 1, 4, None), release: 3, }
  let dependencies : Array[@stn.Dependency] = [
    { before: "a", after: "b", kind: "FS", min_lag: 1, max_lag: Some(1), },
    { before: "a", after: "b", kind: "SS", min_lag: 3, max_lag: Some(3), },
    { before: "a", after: "b", kind: "FF", min_lag: 2, max_lag: Some(2), },
    { before: "a", after: "b", kind: "SF", min_lag: 4, max_lag: Some(4), },
    { before: "b", after: "a", kind: "SS", min_lag: -3, max_lag: Some(-3), },
  ]
  let p = @stn.planning_problem([a, b], dependencies)
  let expected = [
    ("t0f", "t1s", 1),
    ("t0s", "t1s", 3),
    ("t0f", "t1f", 2),
    ("t0s", "t1f", 4),
    ("t1s", "t0s", -3),
  ]
  for i, (from, to, lag) in expected {
    let rule = p.rules[6 + i]
    assert_eq(rule.id, "dependency" + i.to_string())
    assert_eq(
      (rule.from, rule.to, rule.lower, rule.upper),
      (from, to, Some(lag), Some(lag)),
    )
  }
  guard @stn.plan(p) is @stn.Planned(schedule, _) else {
    fail("expected a plan")
  }
  assert_eq(schedule, [
    { id: "a", start: 0L, finish: 2L, },
    { id: "b", start: 3L, finish: 4L, },
  ])
  assert_true(@stn.verify_plan(p, schedule))
}

///|
test "built-in planning rules preserve task positions and windows" {
  let tasks : Array[@stn.Task] = Array::makei(24, i => {
    id: "task-" + (24 - i).to_string(),
    min_duration: 2,
    max_duration: 3,
    release: 4 * i,
    deadline: 4 * i + 2,
    resource: None,
  })
  let p = @stn.planning_problem(tasks, [])
  assert_eq(
    (p.names[0], p.names.length(), p.rules.length()),
    ("origin", 49, 72),
  )
  for i, t in tasks {
    let suffix = i.to_string()
    let start = "t" + suffix + "s"
    let finish = "t" + suffix + "f"
    assert_eq((p.names[2 * i + 1], p.names[2 * i + 2]), (start, finish))
    assert_eq(p.rules[3 * i], {
      id: "duration" + suffix,
      from: start,
      to: finish,
      lower: Some(2),
      upper: Some(3),
    })
    assert_eq(p.rules[3 * i + 1], {
      id: "release" + suffix,
      from: "origin",
      to: start,
      lower: Some(t.release),
      upper: None,
    })
    assert_eq(p.rules[3 * i + 2], {
      id: "deadline" + suffix,
      from: "origin",
      to: finish,
      lower: None,
      upper: Some(t.deadline),
    })
  }
  guard @stn.plan(p, max_nodes=1, max_work=122547)
    is @stn.Planned(schedule, stats) else {
    fail("expected a plan at the exact budget")
  }
  let expected : Array[@stn.ScheduledTask] = tasks.map(t => {
    id: t.id,
    start: t.release.to_int64(),
    finish: t.deadline.to_int64(),
  })
  assert_eq(schedule, expected)
  assert_eq((stats.nodes, stats.charged_work), (1, 122547))
  assert_true(@stn.verify_plan(p, schedule))

  p.names[1] = "renamed"
  p.rules[0] = { ..p.rules[0], id: "edited", }
  let rebuilt = @stn.planning_problem(tasks, [])
  assert_eq((rebuilt.names[1], rebuilt.rules[0].id), ("t0s", "duration0"))
}

///|
test "task validation and ordered dependency endpoint errors" {
  let a = task("a", 1, 5, None)
  let b = task("b", 1, 5, None)
  let invalid : @stn.Dependency = {
    before: "missing-before",
    after: "missing-after",
    kind: "XX",
    min_lag: 0,
    max_lag: Some(-1),
  }
  for
    (tasks, dependency, expected) in [
      ([a, a], invalid, "invalid or duplicate task id"),
      ([a, b], invalid, "unknown task: missing-before"),
      ([a, b], { ..invalid, before: "a", }, "unknown task: missing-after"),
      (
        [a, b],
        { ..invalid, before: "a", after: "b", },
        "dependency kind must be FS/SS/FF/SF and lag within +/-1000000",
      ),
      (
        [a, b],
        { ..invalid, before: "a", after: "b", kind: "FS", },
        "invalid maximum lag",
      ),
    ] {
    let actual = try {
      @stn.planning_problem(tasks, [dependency]) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(actual, Some(("invalid_input", expected)))
  }
}

///|
test "planning model limits and invalid fields" {
  for
    tasks in [
      [],
      Array::makei(25, i => task(i.to_string(), 1, 4, None)),
      [task("a", 0, 4, None)],
      [task("a", 1, 4, Some("bad resource"))],
      [task("a", 1, 4, None), task("a", 1, 4, None)],
    ] {
    let bad = try {
      @stn.planning_problem(tasks, []) |> ignore
      false
    } catch {
      @stn.StnError(_, _) => true
    }
    assert_true(bad)
  }
  let p = @stn.planning_problem([task("a", 3, 2, None)], [])
  guard @stn.plan(p) is @stn.Unschedulable(_) else { fail("window conflict") }
}

///|
test "maximum task and dependency counts preserve work accounting" {
  let p = @stn.planning_problem(
    Array::makei(24, i => task(i.to_string(), 1, 4, None)),
    Array::makei(64, i => {
      before: (i % 24).to_string(),
      after: ((i + 1) % 24).to_string(),
      kind: "SS",
      min_lag: 0,
      max_lag: Some(0),
    }),
  )
  // 49 points and 224 arcs. Each dependency contributes both bounds.
  let failed = try {
    @stn.plan(p, max_work=128946) |> ignore
    false
  } catch {
    @stn.StnError(code, _) => code == "limit_exceeded"
  }
  assert_true(failed)
  guard @stn.plan(p, max_work=128947) is @stn.Planned(s, stats) else {
    fail("plan")
  }
  assert_eq(stats, { nodes: 1, pruned: 0, decisions: 0, charged_work: 128947, })
  assert_true(@stn.verify_plan(p, s))
}

///|
test "planning relaxes signed arcs at the edited graph limits" {
  let p = @stn.planning_problem([task("edited", 1, 1000000, None)], [])
  let path = ["t0f", "t0s"]
  for i = 3; i < 64; i = i + 1 {
    let name = "extra" + i.to_string()
    p.names.push(name)
    path.push(name)
  }
  path.push("origin")
  p.rules.clear()
  // Reverse order makes propagation from the first point take 63 passes.
  for i = path.length() - 2; i >= 0; i = i - 1 {
    p.rules.push({
      id: "path" + i.to_string(),
      from: path[i],
      to: path[i + 1],
      lower: Some(-1000000),
      upper: Some(-1000000),
    })
  }
  // There are two arcs per rule. The neutral loops fill the 1024-arc limit.
  let chain_rules = p.rules.length()
  for i = chain_rules; i < 512; i = i + 1 {
    p.rules.push({
      id: "loop" + i.to_string(),
      from: "origin",
      to: "origin",
      lower: Some(0),
      upper: Some(0),
    })
  }
  let work = 328832
  guard @stn.plan(p, max_nodes=1, max_work=work)
    is @stn.Planned(schedule, stats) else {
    fail("expected a plan at the 64-point, 1024-arc budget")
  }
  assert_eq(schedule, [{ id: "edited", start: 62000000L, finish: 63000000L, }])
  assert_eq(stats, { nodes: 1, pruned: 0, decisions: 0, charged_work: work, })
  let short = try {
    @stn.plan(p, max_nodes=1, max_work=work - 1) |> ignore
    None
  } catch {
    @stn.StnError(code, message) => Some((code, message))
  }
  assert_eq(
    short,
    Some(
      (
        "limit_exceeded", "planning work budget exhausted; no feasibility conclusion",
      ),
    ),
  )

  // Both arcs of each edited loop now lower the origin by a million.
  // This exceeds a signed 32-bit potential before the last round.
  for i = chain_rules; i < p.rules.length(); i = i + 1 {
    p.rules[i] = { ..p.rules[i], lower: Some(1000000), upper: Some(-1000000), }
  }
  guard @stn.plan(p, max_nodes=1, max_work=work) is @stn.Unschedulable(cycle) else {
    fail("expected an inconsistent graph at the same work budget")
  }
  assert_eq(cycle, { nodes: 1, pruned: 1, decisions: 0, charged_work: work, })

  let old = p.rules[511]
  p.rules[511] = { ..old, upper: Some(1000001), }
  let wide = try {
    @stn.plan(p, max_work=1) |> ignore
    None
  } catch {
    @stn.StnError(code, message) => Some((code, message))
  }
  assert_eq(
    wide,
    Some(("invalid_input", "bounds must be integers in -1000000..1000000")),
  )
}

///|
test "planning root validation keeps edited endpoint and bound precedence" {
  let p = @stn.planning_problem([task("edited", 1, 2, None)], [])
  let original = p.rules[0]
  let no_bounds = { ..original, lower: None, upper: None, }
  for
    (from, to, expected) in [
      ("missingFrom", "missingTo", "unknown timepoint: missingFrom"),
      (original.from, "missingTo", "unknown timepoint: missingTo"),
      (
        original.from,
        original.to,
        "constraint must have a lower or upper bound",
      ),
    ] {
    p.rules[0] = { ..no_bounds, from, to, }
    let actual = try {
      @stn.plan(p, max_work=1) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(actual, Some(("invalid_input", expected)))
  }
  let old_name = p.names[1]
  p.names[1] = p.names[0]
  let duplicate = try {
    @stn.plan(p, max_work=1) |> ignore
    None
  } catch {
    @stn.StnError(code, message) => Some((code, message))
  }
  assert_eq(
    duplicate,
    Some(("invalid_input", "invalid or duplicate timepoint name")),
  )
  p.names[1] = old_name
  p.rules[0] = original
  guard @stn.plan(p) is @stn.Planned(schedule, _) else {
    fail("expected a plan after restoring inputs")
  }
  assert_true(@stn.verify_plan(p, schedule))
}

///|
test "planning revalidates edited rule IDs in input order" {
  let p = @stn.planning_problem(
    [task("a", 1, 4, None), task("b", 1, 4, None)],
    [{ before: "a", after: "b", kind: "FS", min_lag: 0, max_lag: None, }],
  )
  guard @stn.plan(p) is @stn.Planned(expected, stats) else {
    fail("expected the standard model to plan")
  }
  let last = p.rules.length() - 1
  let dependency = p.rules[last]
  let first = p.rules[0]
  let valid_id = "A._-" + "z".repeat(60)
  for id in ["", "dependency0\u{e9}", valid_id + "z", first.id] {
    p.rules[last] = { ..dependency, id, from: "missing", }
    let actual = try {
      @stn.plan(p, max_work=1) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(
      actual,
      Some(("invalid_input", "invalid or duplicate constraint id")),
    )
  }
  p.rules[0] = { ..first, from: "earlier", }
  let first_error = try {
    @stn.plan(p, max_work=1) |> ignore
    None
  } catch {
    @stn.StnError(code, message) => Some((code, message))
  }
  assert_eq(first_error, Some(("invalid_input", "unknown timepoint: earlier")))
  p.rules[0] = first
  p.rules[last] = { ..dependency, id: valid_id, }
  guard @stn.plan(p, max_work=stats.charged_work)
    is @stn.Planned(edited, edited_stats) else {
    fail("expected a plan with a valid replacement ID")
  }
  assert_eq((edited, edited_stats), (expected, stats))
  assert_true(@stn.verify_plan(p, edited))
  p.rules[last] = dependency
  p.rules.push({ ..first, from: "missing", })
  let appended = try {
    @stn.plan(p, max_work=1) |> ignore
    None
  } catch {
    @stn.StnError(code, message) => Some((code, message))
  }
  assert_eq(
    appended,
    Some(("invalid_input", "invalid or duplicate constraint id")),
  )
  ignore(p.rules.pop())
  guard @stn.plan(p, max_work=stats.charged_work)
    is @stn.Planned(restored, restored_stats) else {
    fail("expected the restored model to plan")
  }
  assert_eq((restored, restored_stats), (expected, stats))
}

///|
test "root endpoint lookup uses current names and checks unknown self endpoints" {
  let p = @stn.planning_problem([task("edited", 1, 4, None)], [])
  p.names[0] = "epoch"
  for i, c in p.rules {
    if c.from == "origin" {
      p.rules[i] = { ..c, from: "epoch", }
    }
  }
  let self_rule : @stn.Constraint = {
    id: "root-loop",
    from: "epoch",
    to: "epoch",
    lower: None,
    upper: Some(0),
  }
  p.rules.push(self_rule)
  let last = p.rules.length() - 1
  guard @stn.plan(p) is @stn.Planned(expected, stats) else {
    fail("expected a plan with the renamed root")
  }
  for
    (from, to, name) in [
      ("missing", "missing", "missing"),
      ("earlier", "later", "earlier"),
      ("epoch", "missing", "missing"),
    ] {
    p.rules[last] = { ..self_rule, from, to, lower: None, upper: None, }
    let actual = try {
      @stn.plan(p, max_work=1) |> ignore
      None
    } catch {
      @stn.StnError(code, message) => Some((code, message))
    }
    assert_eq(actual, Some(("invalid_input", "unknown timepoint: " + name)))
  }
  p.rules[last] = self_rule
  guard @stn.plan(p, max_work=stats.charged_work)
    is @stn.Planned(restored, final_stats) else {
    fail("expected a plan at the original budget after restoring the rule")
  }
  assert_eq((restored, final_stats), (expected, stats))
  assert_true(@stn.verify_plan(p, restored))
}
