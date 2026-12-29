import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { describe, it } from "node:test";

import { sha256Base64Url } from "../src/crypto.ts";
import { handleRequest } from "../src/index.ts";
import { isMetadataClientId, matchesRedirectUri } from "../src/oauth.ts";
import type { AISnapshot, D1Database, D1PreparedStatement, Env } from "../src/types.ts";

const SCHEMA_SQL = readFileSync(new URL("../schema.sql", import.meta.url), "utf8");
const ORIGIN = "https://mcp.grade.migueltaibo.com";

function createTestEnv(): Env {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec(SCHEMA_SQL);

  const db: D1Database = {
    prepare(query: string): D1PreparedStatement {
      let bound: unknown[] = [];
      const stmt: D1PreparedStatement = {
        bind(...values: unknown[]) {
          bound = values.map((v) => (v === undefined ? null : v));
          return stmt;
        },
        async first<T = Record<string, unknown>>(column?: string): Promise<T | null> {
          const row = sqlite.prepare(query).get(...(bound as never[])) as
            | Record<string, unknown>
            | undefined;
          if (!row) return null;
          if (column) return (row[column] as T) ?? null;
          return row as T;
        },
        async all<T = Record<string, unknown>>(): Promise<{ results: T[] }> {
          const rows = sqlite.prepare(query).all(...(bound as never[])) as T[];
          return { results: rows };
        },
        async run(): Promise<{ success: boolean; meta: { changes?: number } }> {
          const info = sqlite.prepare(query).run(...(bound as never[]));
          return { success: true, meta: { changes: Number(info.changes) } };
        },
      };
      return stmt;
    },
  };

  return { DB: db };
}

function sampleSnapshot(): AISnapshot {
  return {
    version: 1,
    generatedAt: "2026-12-11T20:00:00Z",
    hasStudy: true,
    study: {
      name: "Ingeniería Informática",
      institution: "UDC",
      studyType: "Universidad",
      years: 4,
      termsPerYear: 2,
      termName: "Cuatrimestre",
      yearName: "Año",
      usesCredits: true,
    },
    record: {
      average: 7.45,
      passedCredits: 6,
      totalCredits: 12,
      completedCount: 1,
      passedCount: 1,
      totalCount: 2,
      usesCredits: true,
      byYear: [
        {
          year: 1,
          label: "1º Año",
          average: 7.45,
          passedCredits: 6,
          totalCredits: 6,
          completedCount: 1,
          passedCount: 1,
          totalCount: 1,
        },
        {
          year: 2,
          label: "2º Año",
          average: null,
          passedCredits: 0,
          totalCredits: 6,
          completedCount: 0,
          passedCount: 0,
          totalCount: 1,
        },
      ],
    },
    courses: [
      {
        year: 1,
        label: "1º Año",
        subjects: [
          {
            id: "11111111-1111-1111-1111-111111111111",
            name: "Estructura de Computadores",
            year: 1,
            yearLabel: "1º Año",
            term: 2,
            relativeTerm: 2,
            termLabel: "2º Cuatrimestre",
            ectsCredits: 6,
            isPerTerm: false,
            isSingleGrade: false,
            isUndecided: false,
            rounding: "Sin redondear",
            hasHonors: false,
            annotations: "",
            activeSession: "ordinary",
            ordinary: {
              session: "ordinary",
              label: "Ordinaria",
              isNotPresented: false,
              worst: 7.45,
              best: 7.45,
              threshold: 5,
              status: "guaranteed",
              neededAverage: null,
              enteredCount: 2,
              leafCount: 2,
              isComplete: true,
              verdict: "Aprobada",
              evaluation: {
                kind: "group",
                name: "Nota final",
                combination: "weightedAverage",
                children: [
                  {
                    kind: "grade",
                    name: "Prácticas",
                    weight: 0.4,
                    scaleMax: 10,
                    grade: { value: 8, outOf: 10, normalized: 8, carriedOver: false, locked: false },
                  },
                  {
                    kind: "grade",
                    name: "Examen",
                    weight: 0.6,
                    scaleMax: 10,
                    isFinalExam: true,
                    grade: { value: 7.08, outOf: 10, normalized: 7.08, carriedOver: false, locked: false },
                  },
                ],
              },
            },
            extraordinary: null,
          },
        ],
      },
      {
        year: 2,
        label: "2º Año",
        subjects: [
          {
            id: "22222222-2222-2222-2222-222222222222",
            name: "Estadística",
            year: 2,
            yearLabel: "2º Año",
            term: 3,
            relativeTerm: 1,
            termLabel: "1º Cuatrimestre",
            ectsCredits: 6,
            isPerTerm: false,
            isSingleGrade: false,
            isUndecided: false,
            rounding: "Sin redondear",
            hasHonors: false,
            annotations: "Traer calculadora",
            activeSession: "ordinary",
            ordinary: {
              session: "ordinary",
              label: "Ordinaria",
              examDate: "2027-01-14T09:00:00Z",
              isNotPresented: false,
              worst: 3.1,
              best: 9.5,
              threshold: 5,
              status: "possible",
              neededAverage: 2.97,
              enteredCount: 2,
              leafCount: 3,
              isComplete: false,
              verdict: "Necesitas un 3.0 de media",
              evaluation: {
                kind: "formula",
                name: "Nota final",
                expression: "P + C + 0,1 × (8 − C) × F",
                children: [
                  {
                    kind: "grade",
                    name: "Prácticas de laboratorio",
                    variable: "P",
                    scaleMax: 2,
                    grade: { value: 1.5, outOf: 2, normalized: 1.5, carriedOver: false, locked: false },
                    recovery: "No recuperable (se mantiene la nota de ordinaria)",
                  },
                  {
                    kind: "grade",
                    name: "Controles",
                    variable: "C",
                    scaleMax: 2,
                    grade: { value: 1.6, outOf: 2, normalized: 1.6, carriedOver: false, locked: false },
                  },
                  {
                    kind: "grade",
                    name: "Examen final",
                    variable: "F",
                    scaleMax: 10,
                    isFinalExam: true,
                  },
                ],
              },
            },
            extraordinary: null,
          },
        ],
      },
    ],
    dates: [
      {
        id: "22222222-2222-2222-2222-222222222222/grade.p3",
        subjectID: "22222222-2222-2222-2222-222222222222",
        subjectName: "Estadística",
        year: 2,
        termLabel: "1º Cuatrimestre",
        title: "Entrega Práctica 3",
        date: "2026-12-15T22:59:00Z",
        kind: "work",
        isGraded: false,
      },
      {
        id: "22222222-2222-2222-2222-222222222222/exam.ordinary",
        subjectID: "22222222-2222-2222-2222-222222222222",
        subjectName: "Estadística",
        year: 2,
        termLabel: "1º Cuatrimestre",
        title: "Examen final · Ordinaria",
        date: "2027-01-14T09:00:00Z",
        kind: "exam",
        isGraded: false,
      },
    ],
    activeScheduleID: "33333333-3333-3333-3333-333333333333",
    schedules: [
      {
        id: "33333333-3333-3333-3333-333333333333",
        name: "1º Cuatrimestre",
        startDate: "2026-09-07T00:00:00Z",
        endDate: "2026-12-22T00:00:00Z",
        classes: [
          {
            id: "44444444-4444-4444-4444-444444444444",
            subjectID: "22222222-2222-2222-2222-222222222222",
            title: "Estadística",
            label: "Teoría",
            weekday: 2,
            weekdayName: "Lunes",
            startMinutes: 540,
            endMinutes: 660,
            timeText: "9:00 – 11:00",
            room: "Aula 2.1",
          },
          {
            id: "55555555-5555-5555-5555-555555555555",
            subjectID: "22222222-2222-2222-2222-222222222222",
            title: "Estadística",
            label: "Prácticas",
            weekday: 4,
            weekdayName: "Miércoles",
            startMinutes: 660,
            endMinutes: 780,
            timeText: "11:00 – 13:00",
            room: "Lab 1",
          },
        ],
        freeDays: [
          { name: "Puente", start: "2026-12-07T00:00:00Z", end: "2026-12-08T00:00:00Z" },
        ],
        overrides: [],
      },
    ],
    archives: [],
  };
}

async function req(
  env: Env,
  path: string,
  init: RequestInit = {},
  now = new Date("2026-12-11T21:00:00Z"),
): Promise<Response> {
  return handleRequest(new Request(`${ORIGIN}${path}`, init), env, now);
}

describe("grade-mcp worker", () => {
  it("runs full OAuth 2.1 PKCE pairing flow and serves MCP tools", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-11T21:00:00Z");

    // 1. Unauthenticated MCP returns 401 with RFC 9728 WWW-Authenticate header.
    const unauth = await req(env, "/mcp", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize" }),
    }, now);
    assert.equal(unauth.status, 401);
    assert.match(
      unauth.headers.get("WWW-Authenticate") ?? "",
      /resource_metadata="https:\/\/mcp\.grade\.migueltaibo\.com\/\.well-known\/oauth-protected-resource"/,
    );

    // 2. Discovery metadata endpoints.
    const prm = await (await req(env, "/.well-known/oauth-protected-resource", {}, now)).json() as Record<string, unknown>;
    assert.equal(prm.resource, `${ORIGIN}/mcp`);
    const asm = await (await req(env, "/.well-known/oauth-authorization-server", {}, now)).json() as Record<string, unknown>;
    assert.equal(asm.authorization_endpoint, `${ORIGIN}/oauth/authorize`);
    assert.equal(asm.token_endpoint, `${ORIGIN}/oauth/token`);

    // 3. Create channel and upload snapshot from Grade.
    const channelRes = await req(env, "/api/channels", { method: "POST" }, now);
    assert.equal(channelRes.status, 201);
    const { writeToken } = (await channelRes.json()) as { channelId: string; writeToken: string };
    assert.ok(writeToken.startsWith("grw_"));

    const putRes = await req(
      env,
      "/api/snapshot",
      {
        method: "PUT",
        headers: {
          Authorization: `Bearer ${writeToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(sampleSnapshot()),
      },
      now,
    );
    assert.equal(putRes.status, 200);

    // 4. Dynamic Client Registration.
    const dcrRes = await req(
      env,
      "/oauth/register",
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          client_name: "Claude",
          redirect_uris: ["https://claude.ai/api/mcp/auth_callback"],
        }),
      },
      now,
    );
    assert.equal(dcrRes.status, 201);
    const { client_id: clientId } = (await dcrRes.json()) as { client_id: string };

    // 5. PKCE challenge + authorize GET renders form.
    const verifier = "verifier-secret-string-for-pkce-s256-check-123456";
    const challenge = await sha256Base64Url(verifier);
    const authUrl =
      `/oauth/authorize?response_type=code&client_id=${encodeURIComponent(clientId)}` +
      `&redirect_uri=${encodeURIComponent("https://claude.ai/api/mcp/auth_callback")}` +
      `&code_challenge=${encodeURIComponent(challenge)}&code_challenge_method=S256&state=xyz`;
    const getAuth = await req(env, authUrl, {}, now);
    assert.equal(getAuth.status, 200);
    const html = await getAuth.text();
    assert.match(html, /Claude/);
    assert.match(html, /claude\.ai/);

    // 6. Grade generates an 8-char pairing code; user submits it with hyphen (read+write unless the app says otherwise).
    const pairRes = await req(
      env,
      "/api/pair",
      { method: "POST", headers: { Authorization: `Bearer ${writeToken}` } },
      now,
    );
    assert.equal(pairRes.status, 201);
    const { code, formattedCode } = (await pairRes.json()) as { code: string; formattedCode: string };
    assert.equal(code.length, 8);
    assert.match(formattedCode, /^[23456789A-HJ-NP-Z]{4}-[23456789A-HJ-NP-Z]{4}$/);

    const form = new FormData();
    form.set("client_id", clientId);
    form.set("redirect_uri", "https://claude.ai/api/mcp/auth_callback");
    form.set("code_challenge", challenge);
    form.set("state", "xyz");
    form.set("pairing_code", formattedCode);

    const postAuth = await req(env, "/oauth/authorize", { method: "POST", body: form }, now);
    assert.equal(postAuth.status, 302);
    const location = new URL(postAuth.headers.get("Location")!);
    assert.equal(location.searchParams.get("state"), "xyz");
    const authCode = location.searchParams.get("code")!;
    assert.ok(authCode.startsWith("grc_"));

    // Pairing code is single-use.
    const replayPair = await req(env, "/oauth/authorize", { method: "POST", body: form }, now);
    assert.equal(replayPair.status, 400);

    // 7. Wrong PKCE verifier fails and consumes the auth code (Wait: test fresh code after wrong verifier).
    const tokenRes = await req(
      env,
      "/oauth/token",
      {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          grant_type: "authorization_code",
          code: authCode,
          redirect_uri: "https://claude.ai/api/mcp/auth_callback",
          client_id: clientId,
          code_verifier: verifier,
        }),
      },
      now,
    );
    assert.equal(tokenRes.status, 200);
    const { access_token: accessToken } = (await tokenRes.json()) as { access_token: string };
    assert.ok(accessToken.startsWith("grt_"));

    // Reusing the auth code fails.
    const replayToken = await req(
      env,
      "/oauth/token",
      {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          grant_type: "authorization_code",
          code: authCode,
          redirect_uri: "https://claude.ai/api/mcp/auth_callback",
          client_id: clientId,
          code_verifier: verifier,
        }),
      },
      now,
    );
    assert.equal(replayToken.status, 400);

    // 8. MCP initialize, tools/list, and every tool call.
    const mcpCall = async (method: string, params?: Record<string, unknown>, id: number | undefined = 1) => {
      const payload: Record<string, unknown> = { jsonrpc: "2.0", method };
      if (id !== undefined) payload.id = id;
      if (params) payload.params = params;
      return req(
        env,
        "/mcp",
        {
          method: "POST",
          headers: {
            Authorization: `Bearer ${accessToken}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify(payload),
        },
        now,
      );
    };

    const init = await (await mcpCall("initialize", { protocolVersion: "2025-03-26" })).json() as {
      result: { protocolVersion: string; serverInfo: { name: string } };
    };
    assert.equal(init.result.protocolVersion, "2025-03-26");
    assert.equal(init.result.serverInfo.name, "grade-mcp");

    const notif = await mcpCall("notifications/initialized", undefined, undefined);
    assert.equal(notif.status, 202);

    const listTools = await (await mcpCall("tools/list")).json() as {
      result: { tools: Array<{ name: string; annotations?: { readOnlyHint?: boolean } }> };
    };
    assert.deepEqual(
      listTools.result.tools.map((t) => t.name),
      [
        "list_subjects",
        "get_subject",
        "upcoming_dates",
        "get_schedule",
        "set_grade",
        "set_date",
        "set_notes",
        "add_subject",
        "edit_evaluation",
        "edit_schedule",
        "list_changes",
      ],
    );
    assert.equal(listTools.result.tools[0].annotations?.readOnlyHint, true);

    // list_subjects filtered by year (also returns overall academic record)
    const subjectsResp = await (
      await mcpCall("tools/call", { name: "list_subjects", arguments: { year: 2 } })
    ).json() as { result: { content: Array<{ text: string }> } };
    const subjectsData = JSON.parse(subjectsResp.result.content[0].text);
    assert.equal(subjectsData.count, 1);
    assert.equal(subjectsData.subjects[0].name, "Estadística");
    assert.equal(subjectsData.subjects[0].neededAverage, 2.97);
    assert.equal(subjectsData.record.average, 7.45);

    // get_subject with accent-insensitive partial match
    const subjResp = await (
      await mcpCall("tools/call", { name: "get_subject", arguments: { subject: "estadistica" } })
    ).json() as { result: { content: Array<{ text: string }> } };
    const subjData = JSON.parse(subjResp.result.content[0].text);
    assert.equal(subjData.name, "Estadística");
    assert.equal(subjData.annotations, "Traer calculadora");
    assert.equal(subjData.ordinary.evaluation.kind, "formula");

    // upcoming_dates within 10 days only returns Dec 15 assignment, not Jan 14 exam
    const datesResp = await (
      await mcpCall("tools/call", { name: "upcoming_dates", arguments: { days: 10 } })
    ).json() as { result: { content: Array<{ text: string }> } };
    const datesData = JSON.parse(datesResp.result.content[0].text);
    assert.equal(datesData.count, 1);
    assert.equal(datesData.dates[0].title, "Entrega Práctica 3");

    // get_schedule filtered by "lunes"
    const schedResp = await (
      await mcpCall("tools/call", { name: "get_schedule", arguments: { day: "lunes" } })
    ).json() as { result: { content: Array<{ text: string }> } };
    const schedData = JSON.parse(schedResp.result.content[0].text);
    assert.equal(schedData.schedule.classes.length, 1);
    assert.equal(schedData.schedule.classes[0].room, "Aula 2.1");

    // get_record
    const recResp = await (
      await mcpCall("tools/call", { name: "get_record", arguments: {} })
    ).json() as { result: { content: Array<{ text: string }> } };
    const recData = JSON.parse(recResp.result.content[0].text);
    assert.equal(recData.record.average, 7.45);
    assert.equal(recData.completedSubjects.length, 1);
  });

  it("supports personal Bearer tokens, ETag snapshot reads, revocation, and channel deletion", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-11T21:00:00Z");

    const { writeToken } = (await (await req(env, "/api/channels", { method: "POST" }, now)).json()) as {
      writeToken: string;
    };
    await req(
      env,
      "/api/snapshot",
      {
        method: "PUT",
        headers: { Authorization: `Bearer ${writeToken}`, "Content-Type": "application/json" },
        body: JSON.stringify(sampleSnapshot()),
      },
      now,
    );

    // Create personal token (e.g. for TPCloud Brain).
    const createRes = await req(
      env,
      "/api/tokens",
      {
        method: "POST",
        headers: { Authorization: `Bearer ${writeToken}`, "Content-Type": "application/json" },
        body: JSON.stringify({ name: "TPCloud Brain" }),
      },
      now,
    );
    assert.equal(createRes.status, 201);
    const { id: tokenId, token: personalToken } = (await createRes.json()) as {
      id: string;
      token: string;
    };
    assert.ok(personalToken.startsWith("grt_"));

    // Read snapshot with personal token + ETag 304 support.
    const snapRes = await req(
      env,
      "/api/snapshot",
      { headers: { Authorization: `Bearer ${personalToken}` } },
      now,
    );
    assert.equal(snapRes.status, 200);
    const etag = snapRes.headers.get("ETag")!;
    assert.ok(etag);
    const notModified = await req(
      env,
      "/api/snapshot",
      { headers: { Authorization: `Bearer ${personalToken}`, "If-None-Match": etag } },
      now,
    );
    assert.equal(notModified.status, 304);

    // Weak ETag (as rewritten by Cloudflare gzip compression) must also match for 304.
    const weakNotModified = await req(
      env,
      "/api/snapshot",
      { headers: { Authorization: `Bearer ${personalToken}`, "If-None-Match": `W/${etag}` } },
      now,
    );
    assert.equal(weakNotModified.status, 304);

    // Token list shows the personal token with lastUsedAt populated and never exposes the raw token.
    const listRes = await (
      await req(env, "/api/tokens", { headers: { Authorization: `Bearer ${writeToken}` } }, now)
    ).json() as { tokens: Array<{ id: string; name: string; kind: string; lastUsedAt: number | null }> };
    assert.equal(listRes.tokens.length, 1);
    assert.equal(listRes.tokens[0].name, "TPCloud Brain");
    assert.equal(listRes.tokens[0].kind, "personal");
    assert.equal(listRes.tokens[0].lastUsedAt, now.getTime());

    // Revoking token immediately blocks MCP and snapshot reads.
    const revokeRes = await req(
      env,
      `/api/tokens/${tokenId}`,
      { method: "DELETE", headers: { Authorization: `Bearer ${writeToken}` } },
      now,
    );
    assert.equal(revokeRes.status, 200);
    const afterRevoke = await req(
      env,
      "/api/snapshot",
      { headers: { Authorization: `Bearer ${personalToken}` } },
      now,
    );
    assert.equal(afterRevoke.status, 401);

    // Create another token, then delete the whole channel — cascades everything.
    const { token: token2 } = (await (
      await req(
        env,
        "/api/tokens",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${writeToken}`, "Content-Type": "application/json" },
          body: JSON.stringify({ name: "Claude Code" }),
        },
        now,
      )
    ).json()) as { token: string };

    const delRes = await req(
      env,
      "/api/channel",
      { method: "DELETE", headers: { Authorization: `Bearer ${writeToken}` } },
      now,
    );
    assert.equal(delRes.status, 200);

    const afterDelete = await req(
      env,
      "/mcp",
      {
        method: "POST",
        headers: { Authorization: `Bearer ${token2}`, "Content-Type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" }),
      },
      now,
    );
    assert.equal(afterDelete.status, 401);
  });

  it("serves several subscribable calendars, each at its own address, apart from the AI copy", async () => {
    const env = createTestEnv();
    const created = await (await req(env, "/api/channels", { method: "POST" })).json() as { writeToken: string };
    const auth = { Authorization: `Bearer ${created.writeToken}` };
    const ics = (name: string) => `BEGIN:VCALENDAR\r\nVERSION:2.0\r\nX-WR-CALNAME:${name}\r\nEND:VCALENDAR\r\n`;

    assert.equal((await req(env, "/api/calendars", { method: "POST" })).status, 401);
    const all = await (await req(env, "/api/calendars", { method: "POST", headers: auth })).json() as { id: string; token: string };
    const classes = await (await req(env, "/api/calendars", { method: "POST", headers: auth })).json() as { id: string; token: string };
    assert.match(all.token, /^grc_/);
    assert.notEqual(all.token, classes.token);

    // Empty until the app writes it; only a calendar is taken.
    assert.equal((await req(env, `/calendar/${all.token}.ics`)).status, 404);
    assert.equal((await req(env, `/api/calendars/${all.id}`, { method: "PUT", headers: auth, body: "hola" })).status, 400);
    assert.equal((await req(env, `/api/calendars/${all.id}`, { method: "PUT", headers: auth, body: ics("Grade") })).status, 200);
    assert.equal((await req(env, `/api/calendars/${classes.id}`, { method: "PUT", headers: auth, body: ics("Clases") })).status, 200);

    const feed = await req(env, `/calendar/${all.token}.ics`);
    assert.equal(feed.status, 200);
    assert.equal(feed.headers.get("Content-Type"), "text/calendar; charset=utf-8");
    assert.equal(await feed.text(), ics("Grade"));
    assert.equal(await (await req(env, `/calendar/${classes.token}`)).text(), ics("Clases"));
    const etag = feed.headers.get("ETag") ?? "";
    assert.equal((await req(env, `/calendar/${all.token}.ics`, { headers: { "If-None-Match": etag } })).status, 304);

    // Another channel can't touch them.
    const other = await (await req(env, "/api/channels", { method: "POST" })).json() as { writeToken: string };
    assert.equal((await req(env, `/api/calendars/${all.id}`, { method: "PUT", headers: { Authorization: `Bearer ${other.writeToken}` }, body: ics("x") })).status, 404);

    // A new address replaces the old one, for that calendar only.
    const renewed = await (await req(env, `/api/calendars/${all.id}/token`, { method: "POST", headers: auth })).json() as { token: string };
    assert.equal((await req(env, `/calendar/${all.token}.ics`)).status, 404);
    assert.equal((await req(env, `/calendar/${renewed.token}.ics`)).status, 200);
    assert.equal((await req(env, `/calendar/${classes.token}.ics`)).status, 200);

    // Turning the AI off leaves the calendars alone.
    assert.equal((await req(env, "/api/snapshot", { method: "PUT", headers: auth, body: JSON.stringify(sampleSnapshot()) })).status, 200);
    assert.equal((await req(env, "/api/snapshot", { method: "DELETE", headers: auth })).status, 200);
    assert.equal((await req(env, `/calendar/${renewed.token}.ics`)).status, 200);

    // Deleting one leaves the other; deleting the channel takes everything.
    assert.equal((await req(env, `/api/calendars/${classes.id}`, { method: "DELETE", headers: auth })).status, 200);
    assert.equal((await req(env, `/calendar/${classes.token}.ics`)).status, 404);
    assert.equal((await req(env, "/api/channel", { method: "DELETE", headers: auth })).status, 200);
    assert.equal((await req(env, `/calendar/${renewed.token}.ics`)).status, 404);
  });

  it("queues checked changes from an AI for the app to apply and report", async () => {
    const env = createTestEnv();
    const created = await (await req(env, "/api/channels", { method: "POST" })).json() as { writeToken: string };
    const auth = { Authorization: `Bearer ${created.writeToken}` };
    await req(env, "/api/snapshot", { method: "PUT", headers: auth, body: JSON.stringify(sampleSnapshot()) });
    const token = await (await req(env, "/api/tokens", { method: "POST", headers: auth, body: JSON.stringify({ name: "Claude" }) })).json() as { token: string };
    const call = async (name: string, args: Record<string, unknown>) => {
      const res = await req(env, "/mcp", {
        method: "POST",
        headers: { Authorization: `Bearer ${token.token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
      });
      return (await res.json() as { result: { content: Array<{ text: string }>; isError?: boolean } }).result;
    };

    const tools = await (await req(env, "/mcp", {
      method: "POST",
      headers: { Authorization: `Bearer ${token.token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
    })).json() as { result: { tools: Array<{ name: string }> } };
    for (const name of ["set_grade", "set_date", "set_notes", "add_subject", "edit_evaluation", "edit_schedule", "list_changes"]) {
      assert.ok(tools.result.tools.some((t) => t.name === name), name);
    }

    // Checked against the snapshot before queuing.
    const subject = sampleSnapshot().courses[0].subjects[0];
    assert.equal((await call("set_grade", { subject: "Química", item: "x", value: 5 })).isError, true);
    const badItem = await call("set_grade", { subject: subject.name, item: "No existe", value: 5 });
    assert.equal(badItem.isError, true);
    assert.match(badItem.content[0].text, /Items:/);
    assert.equal((await call("set_date", { subject: subject.name, date: "mañana" })).isError, true);
    assert.equal((await call("add_subject", { name: "Redes", year: 2, items: [{ name: "Examen", weight: 60 }] })).isError, true);

    const item = (function leaf(n: { kind: string; name: string; children?: unknown[] }): string {
      return n.kind === "grade" ? n.name : leaf((n.children as Array<{ kind: string; name: string; children?: unknown[] }>)[0]);
    })(subject.ordinary.evaluation as unknown as { kind: string; name: string; children?: unknown[] });
    const queued = await call("set_grade", { subject: subject.name.toUpperCase(), item, value: 8.5 });
    assert.equal(queued.isError, undefined);
    const { id } = JSON.parse(queued.content[0].text) as { id: string };
    assert.equal((await call("add_subject", { name: "Redes", year: 2, items: [{ name: "Examen", weight: 60, final_exam: true }, { name: "Prácticas", weight: 40, kind: "work" }] })).isError, undefined);
    assert.equal((await call("add_class", { subject: subject.name, weekday: "lunes", start: "9:00", end: "11:00", room: "1.1" })).isError, undefined);

    // The app collects them with the channel's token, oldest first, ids already resolved.
    assert.equal((await req(env, "/api/operations")).status, 401);
    const pending = await (await req(env, "/api/operations", { headers: auth })).json() as { operations: Array<{ id: string; tool: string; args: Record<string, unknown>; summary: string; clientName: string }> };
    assert.deepEqual(pending.operations.map((o) => o.tool), ["set_grade", "add_subject", "add_class"]);
    assert.equal(pending.operations[0].args.subjectID, subject.id);
    assert.equal(pending.operations[0].args.item, item);
    assert.equal(pending.operations[0].clientName, "Claude");
    // What the user reads in Cambios: Spanish numbers and dates, and notes aren't grades.
    assert.equal(pending.operations[0].summary, `${subject.name}: ${item} = 8,5/10`);
    const previewed = async (name: string, args: Record<string, unknown>) =>
      (JSON.parse((await call(name, { subject: subject.name, ...args })).content[0].text) as { change: string }).change;
    assert.match(await previewed("set_date", { date: "2027-01-20T10:00" }), / el 20\/01\/2027 a las 10:00$/);
    assert.match(await previewed("set_date", { date: "2027-01-20" }), / el 20\/01\/2027$/);
    assert.match(await previewed("set_notes", { text: "x" }), /: cambiar las anotaciones$/);
    assert.equal(pending.operations[1].args.items instanceof Array, true);
    assert.equal(pending.operations[2].args.start, 540);

    // And reports back; the AI sees it.
    assert.equal((await req(env, `/api/operations/${id}`, { method: "POST", headers: auth, body: JSON.stringify({ status: "applied" }) })).status, 200);
    const after = await (await req(env, "/api/operations", { headers: auth })).json() as { operations: unknown[] };
    assert.equal(after.operations.length, 5);
    const changes = JSON.parse((await call("list_changes", {})).content[0].text) as { changes: Array<{ id: string; status: string }> };
    assert.equal(changes.changes.find((c) => c.id === id)?.status, "applied");

    // The user can say no to changes.
    const locked = { ...sampleSnapshot(), allowsChanges: false };
    await req(env, "/api/snapshot", { method: "PUT", headers: auth, body: JSON.stringify(locked) });
    assert.equal((await call("set_notes", { subject: subject.name, text: "x" })).isError, true);
  });

  it("validates and queues schedule validity windows, class bounds and exception controls", async () => {
    const env = createTestEnv();
    const created = await (await req(env, "/api/channels", { method: "POST" })).json() as { writeToken: string };
    const auth = { Authorization: `Bearer ${created.writeToken}` };
    await req(env, "/api/snapshot", { method: "PUT", headers: auth, body: JSON.stringify(sampleSnapshot()) });
    const token = await (await req(env, "/api/tokens", { method: "POST", headers: auth, body: JSON.stringify({ name: "Brain" }) })).json() as { token: string };
    const call = async (name: string, args: Record<string, unknown>) => {
      const res = await req(env, "/mcp", {
        method: "POST",
        headers: { Authorization: `Bearer ${token.token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
      });
      return (await res.json() as { result: { content: Array<{ text: string }>; isError?: boolean } }).result;
    };

    // Invalid dates or inverted windows rejected.
    assert.equal((await call("set_schedule", { start_date: "2026-12-20", end_date: "2026-09-07" })).isError, true);
    assert.equal((await call("set_schedule", { start_date: "2026-02-30", end_date: "2026-05-01" })).isError, true);
    assert.equal((await call("set_schedule", { create: true, name: "Q4" })).isError, true);
    assert.equal((await call("add_class", { subject: "Estadística", weekday: "lunes", start: "10:00", end: "11:00", from: "2026-12-20", until: "2026-09-07" })).isError, true);

    // Update active schedule window + free days.
    const updateSched = await call("set_schedule", {
      name: "Q3",
      start_date: "2026-09-07",
      end_date: "2026-12-20",
      free_days: [{ name: "Constitución", start: "2026-12-06", end: "2026-12-08" }],
    });
    assert.equal(updateSched.isError, undefined);

    // Create a new schedule explicitly.
    const newSched = await call("set_schedule", {
      create: true,
      name: "2º Cuatrimestre",
      start_date: "2027-01-25",
      end_date: "2027-05-14",
    });
    assert.equal(newSched.isError, undefined);

    // Classes for a timetable still waiting in the queue: say it's queued, so the AI stops retrying.
    const early = await call("add_class", { subject: "Estadística", weekday: "lunes", start: "9:00", end: "10:00", schedule: "2º Cuatrimestre" });
    assert.equal(early.isError, true);
    assert.match(early.content[0].text, /queued to be created/);
    assert.match(early.content[0].text, /don't retry now/);
    const unknown = await call("add_class", { subject: "Estadística", weekday: "lunes", start: "9:00", end: "10:00", schedule: "Verano" });
    assert.equal(unknown.isError, true);
    assert.match(unknown.content[0].text, /edit_schedule.*create: true/);

    // Add class with explicit from/until bounds and schedule target.
    const boundedClass = await call("add_class", {
      subject: "Estadística",
      weekday: "martes",
      start: "12:30",
      end: "14:30",
      room: "L.0.3",
      type: "Prácticas",
      schedule: "1º Cuatrimestre",
      from: "2026-09-07",
      until: "2026-12-20",
    });
    assert.equal(boundedClass.isError, undefined);

    // Change class with disambiguation and tri-state cancelled=false / reset=true.
    const uncancel = await call("change_class", {
      subject: "Estadística",
      date: "2026-12-15",
      type: "Prácticas",
      original_start: "12:30",
      cancelled: false,
      note: "Defensa P3",
    });
    assert.equal(uncancel.isError, undefined);
    const reset = await call("change_class", {
      subject: "Estadística",
      date: "2026-12-15",
      reset: true,
    });
    assert.equal(reset.isError, undefined);

    const pending = await (await req(env, "/api/operations", { headers: auth })).json() as {
      operations: Array<{ tool: string; args: Record<string, unknown> }>;
    };
    assert.deepEqual(pending.operations.map((o) => o.tool), [
      "set_schedule", "set_schedule", "add_class", "change_class", "change_class",
    ]);
    assert.equal(pending.operations[0].args.scheduleID, "33333333-3333-3333-3333-333333333333");
    assert.equal(pending.operations[0].args.startDate, "2026-09-07");
    assert.equal(pending.operations[0].args.endDate, "2026-12-20");
    assert.equal((pending.operations[0].args.freeDays as unknown[]).length, 1);
    assert.equal(pending.operations[1].args.create, true);
    assert.equal(pending.operations[1].args.scheduleID, null);
    assert.equal(pending.operations[2].args.from, "2026-09-07");
    assert.equal(pending.operations[2].args.until, "2026-12-20");
    assert.equal(pending.operations[2].args.scheduleID, "33333333-3333-3333-3333-333333333333");
    assert.equal(pending.operations[3].args.cancelled, false);
    assert.equal(pending.operations[3].args.originalStart, 750);
    assert.equal(pending.operations[3].args.label, "Prácticas");
    assert.equal(pending.operations[4].args.reset, true);
  });

  it("rejects expired pairing codes and bad PKCE verifiers", async () => {
    const env = createTestEnv();
    const t0 = new Date("2026-12-11T21:00:00Z");
    const tExpired = new Date("2026-12-11T21:06:00Z"); // > 5 min later

    const { writeToken } = (await (await req(env, "/api/channels", { method: "POST" }, t0)).json()) as {
      writeToken: string;
    };
    const { client_id: clientId } = (await (
      await req(
        env,
        "/oauth/register",
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ client_name: "Test", redirect_uris: ["http://localhost:8080/cb"] }),
        },
        t0,
      )
    ).json()) as { client_id: string };

    const challenge = await sha256Base64Url("correct-verifier-123456");

    // Expired pairing code rejected.
    const { code: expiredCode } = (await (
      await req(env, "/api/pair", { method: "POST", headers: { Authorization: `Bearer ${writeToken}` } }, t0)
    ).json()) as { code: string };
    const expiredForm = new FormData();
    expiredForm.set("client_id", clientId);
    expiredForm.set("redirect_uri", "http://localhost:8080/cb");
    expiredForm.set("code_challenge", challenge);
    expiredForm.set("pairing_code", expiredCode);
    const expiredRes = await req(env, "/oauth/authorize", { method: "POST", body: expiredForm }, tExpired);
    assert.equal(expiredRes.status, 400);

    // Valid pairing code, but wrong PKCE verifier at /oauth/token.
    const { code: freshCode } = (await (
      await req(env, "/api/pair", { method: "POST", headers: { Authorization: `Bearer ${writeToken}` } }, t0)
    ).json()) as { code: string };
    const goodForm = new FormData();
    goodForm.set("client_id", clientId);
    goodForm.set("redirect_uri", "http://localhost:8080/cb");
    goodForm.set("code_challenge", challenge);
    goodForm.set("pairing_code", freshCode);
    const authRes = await req(env, "/oauth/authorize", { method: "POST", body: goodForm }, t0);
    assert.equal(authRes.status, 302);
    const authCode = new URL(authRes.headers.get("Location")!).searchParams.get("code")!;

    const badPkce = await req(
      env,
      "/oauth/token",
      {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          grant_type: "authorization_code",
          code: authCode,
          redirect_uri: "http://localhost:8080/cb",
          client_id: clientId,
          code_verifier: "wrong-verifier",
        }),
      },
      t0,
    );
    assert.equal(badPkce.status, 400);
  });

  it("renders legible light/dark OAuth authorize page without form-action redirect blocks and with double-submit guard", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-15T08:00:00Z");

    const { client_id: clientId } = (await (
      await req(
        env,
        "/oauth/register",
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            client_name: "Claude",
            redirect_uris: ["https://claude.ai/api/mcp/auth_callback"],
          }),
        },
        now,
      )
    ).json()) as { client_id: string };

    const challenge = await sha256Base64Url("verifier-for-csp-and-theme-check-123456");
    const authUrl =
      `/oauth/authorize?response_type=code&client_id=${encodeURIComponent(clientId)}` +
      `&redirect_uri=${encodeURIComponent("https://claude.ai/api/mcp/auth_callback")}` +
      `&code_challenge=${encodeURIComponent(challenge)}&code_challenge_method=S256&state=abc`;

    const res = await req(env, authUrl, {}, now);
    assert.equal(res.status, 200);

    // CSP must NOT set `form-action` (which blocks cross-origin 302 OAuth callbacks in Chromium/WebKit).
    const csp = res.headers.get("Content-Security-Policy") ?? "";
    assert.doesNotMatch(csp, /form-action/i);
    assert.match(csp, /frame-ancestors 'none'/);
    const nonceMatch = /script-src 'nonce-([^']+)'/.exec(csp);
    assert.ok(nonceMatch, "Expected script-src nonce in CSP");

    const html = await res.text();
    // Script uses the exact CSP nonce and disables duplicate form submissions.
    assert.ok(html.includes(`<script nonce="${nonceMatch[1]}">`));
    assert.match(html, /button\.disabled = true/);
    // Light/dark theme uses CSS custom properties so dark-mode card/text cannot be overridden by light rules.
    assert.match(html, /--surface:\s*#1c1c1e/);
    assert.match(html, /\.card\s*\{[^}]*background:\s*var\(--surface\)/);

    // Invalid 8-char code returns a clear error on the first POST, also without form-action block.
    const badForm = new FormData();
    badForm.set("client_id", clientId);
    badForm.set("redirect_uri", "https://claude.ai/api/mcp/auth_callback");
    badForm.set("code_challenge", challenge);
    badForm.set("state", "abc");
    badForm.set("pairing_code", "ABCD-EFGH");
    const badRes = await req(env, "/oauth/authorize", { method: "POST", body: badForm }, now);
    assert.equal(badRes.status, 400);
    assert.doesNotMatch(badRes.headers.get("Content-Security-Policy") ?? "", /form-action/i);
    const badHtml = await badRes.text();
    assert.match(badHtml, /no es correcto o ha caducado/);
  });

  it("serves Grade icons and root page metadata so MCP clients show Grade's logo", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-15T09:00:00Z");

    const root = await req(env, "/", {}, now);
    assert.equal(root.status, 200);
    assert.match(root.headers.get("Content-Type") ?? "", /text\/html/);
    const rootHtml = await root.text();
    assert.match(rootHtml, /href="\/favicon\.ico"/);
    assert.match(rootHtml, /href="\/icon\.png"/);
    assert.match(rootHtml, /og:image" content="https:\/\/mcp\.grade\.migueltaibo\.com\/icon\.png"/);

    const ico = await req(env, "/favicon.ico", {}, now);
    assert.equal(ico.status, 200);
    assert.equal(ico.headers.get("Content-Type"), "image/x-icon");
    const icoBytes = new Uint8Array(await ico.arrayBuffer());
    assert.deepEqual(Array.from(icoBytes.slice(0, 6)), [0, 0, 1, 0, 2, 0]); // ICO header, 2 images

    for (const assetPath of ["/favicon.png", "/icon.png", "/apple-touch-icon.png"]) {
      const res = await req(env, assetPath, {}, now);
      assert.equal(res.status, 200);
      assert.equal(res.headers.get("Content-Type"), "image/png");
      const bytes = new Uint8Array(await res.arrayBuffer());
      assert.deepEqual(Array.from(bytes.slice(0, 4)), [0x89, 0x50, 0x4e, 0x47]); // PNG signature

      const head = await req(env, assetPath, { method: "HEAD" }, now);
      assert.equal(head.status, 200);
      assert.equal((await head.arrayBuffer()).byteLength, 0);
    }
  });

  it("edits subject evaluation trees with stable ids, weight validation, dry_run previews, and full tree creation", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-15T09:00:00Z");

    const { writeToken } = (await (await req(env, "/api/channels", { method: "POST" }, now)).json()) as {
      writeToken: string;
    };
    const { token: accessToken } = (await (
      await req(
        env,
        "/api/tokens",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${writeToken}`, "Content-Type": "application/json" },
          body: JSON.stringify({ name: "Claude" }),
        },
        now,
      )
    ).json()) as { token: string };

    // Upload a snapshot with stable ids and a 3-TGR nested group like Algoritmos.
    const snap = sampleSnapshot();
    snap.courses[0].subjects[0].ordinary.evaluation = {
      id: "root",
      kind: "group",
      name: "Algoritmos",
      combination: "weightedAverage",
      children: [
        {
          id: "grp-practicas",
          kind: "group",
          name: "Prácticas",
          weight: 0.4,
          combination: "weightedAverage",
          children: [
            {
              id: "item-tgr1",
              kind: "grade",
              name: "TGR 1",
              weight: 0.3333,
              scaleMax: 10,
              grade: { value: 5, outOf: 10, normalized: 5, carriedOver: false, locked: false },
            },
            {
              id: "item-tgr2",
              kind: "grade",
              name: "TGR 2",
              weight: 0.3333,
              scaleMax: 10,
              grade: { value: 6, outOf: 10, normalized: 6, carriedOver: false, locked: false },
            },
            {
              id: "item-tgr3",
              kind: "grade",
              name: "TGR 3",
              weight: 0.3333,
              scaleMax: 10,
              grade: { value: 7, outOf: 10, normalized: 7, carriedOver: false, locked: false },
            },
          ],
        },
        {
          id: "item-exam",
          kind: "grade",
          name: "Examen final",
          weight: 0.6,
          scaleMax: 10,
          isFinalExam: true,
        },
      ],
    };
    snap.courses[0].subjects[0].name = "Algoritmos";

    const put = await req(
      env,
      "/api/snapshot",
      {
        method: "PUT",
        headers: { Authorization: `Bearer ${writeToken}`, "Content-Type": "application/json" },
        body: JSON.stringify(snap),
      },
      now,
    );
    assert.equal(put.status, 200);

    const call = async (name: string, args: Record<string, unknown>) => {
      const res = await req(
        env,
        "/mcp",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
        },
        now,
      );
      const body = (await res.json()) as { result: { content: Array<{ text: string }>; isError?: boolean } };
      return body.result;
    };

    // 1. get_subject returns generatedAt and stable ids on every item and group.
    const subjRes = await call("get_subject", { subject: "Algoritmos", session: "ordinary" });
    assert.ok(!subjRes.isError);
    const subjData = JSON.parse(subjRes.content[0].text);
    assert.equal(subjData.generatedAt, snap.generatedAt);
    assert.equal(subjData.ordinary.evaluation.id, "root");
    assert.equal(subjData.ordinary.evaluation.children[0].id, "grp-practicas");
    assert.equal(subjData.ordinary.evaluation.children[0].children[0].id, "item-tgr1");

    // 2. update_item rejects weights that don't add up to 100%.
    const badWeight = await call("update_item", {
      subject: "Algoritmos",
      item: "grp-practicas",
      weight: 50,
    });
    assert.equal(badWeight.isError, true);
    assert.match(badWeight.content[0].text, /110%/);

    // 3. update_item dry_run previews rename + rebalanced weights WITHOUT queuing.
    const dryUpdate = await call("update_item", {
      subject: "Algoritmos",
      item: "item-tgr1",
      name: "Práctica 1",
      weight: 0.3333,
      sibling_weights: { "item-tgr2": 0.3333, "item-tgr3": 0.3333 },
      minimum: { threshold: 4, consequence: "cap_at", cap: 4.5 },
      recovery: { rule: "saved_if_at_least", threshold: 5 },
      dry_run: true,
    });
    assert.ok(!dryUpdate.isError);
    const dryUpdateData = JSON.parse(dryUpdate.content[0].text);
    assert.equal(dryUpdateData.dryRun, true);
    assert.equal(dryUpdateData.preservedGrades.length, 1);
    assert.equal(dryUpdateData.preservedGrades[0].from, "TGR 1");
    assert.equal(dryUpdateData.preservedGrades[0].to, "Práctica 1");

    // Confirm nothing was queued by dry_run.
    const opsAfterDry = (await (
      await req(env, "/api/operations", { headers: { Authorization: `Bearer ${writeToken}` } }, now)
    ).json()) as { operations: unknown[] };
    assert.equal(opsAfterDry.operations.length, 0);

    // 4. add_item with rebalance: true adds TGR 4 and rebalances all 4 to 25%.
    const addRes = await call("add_item", {
      subject: "Algoritmos",
      parent: "grp-practicas",
      item: { kind: "grade", name: "TGR 4" },
      rebalance: true,
    });
    assert.ok(!addRes.isError);
    assert.equal(JSON.parse(addRes.content[0].text).queued, true);

    // 5. remove_item dry_run warns about lost grade on TGR 3.
    const dryRemove = await call("remove_item", {
      subject: "Algoritmos",
      item: "item-tgr3",
      rebalance: true,
      dry_run: true,
    });
    assert.ok(!dryRemove.isError);
    const dryRemoveData = JSON.parse(dryRemove.content[0].text);
    assert.equal(dryRemoveData.dryRun, true);
    assert.equal(dryRemoveData.lostGrades.length, 1);
    assert.equal(dryRemoveData.lostGrades[0].name, "TGR 3");
    assert.equal(dryRemoveData.lostGrades[0].value, 7);

    // 6. set_evaluation dry_run preserves kept ids and reports dropped ids as lostGrades.
    const drySet = await call("set_evaluation", {
      subject: "Algoritmos",
      dry_run: true,
      evaluation: {
        kind: "group",
        name: "Algoritmos",
        combination: "weightedAverage",
        children: [
          {
            id: "grp-practicas",
            kind: "group",
            name: "Labs",
            weight: 40,
            combination: "weightedAverage",
            children: [
              { id: "item-tgr1", kind: "grade", name: "Lab 1", weight: 50 },
              { id: "item-tgr2", kind: "grade", name: "Lab 2", weight: 50 },
            ],
          },
          { id: "item-exam", kind: "grade", name: "Examen", weight: 60, final_exam: true },
        ],
      },
    });
    assert.ok(!drySet.isError);
    const drySetData = JSON.parse(drySet.content[0].text);
    assert.equal(drySetData.dryRun, true);
    assert.equal(drySetData.preservedGrades.length, 2);
    assert.equal(drySetData.lostGrades.length, 1);
    assert.equal(drySetData.lostGrades[0].name, "TGR 3");

    // 7. set_evaluation rejects invalid formula variables.
    const badFormula = await call("set_evaluation", {
      subject: "Algoritmos",
      evaluation: {
        kind: "formula",
        name: "Algoritmos",
        expression: "0,4 * P + 0,6 * Z",
        children: [{ kind: "grade", name: "Prácticas", variable: "P" }],
      },
    });
    assert.equal(badFormula.isError, true);
    assert.match(badFormula.content[0].text, /Unknown variable 'Z'/);

    // 8. add_subject accepts a full nested evaluation tree.
    const addFull = await call("add_subject", {
      name: "Bases de Datos",
      year: 2,
      term: 4,
      credits: 6,
      evaluation: {
        kind: "group",
        name: "Bases de Datos",
        combination: "weightedAverage",
        children: [
          {
            kind: "group",
            name: "Prácticas",
            weight: 30,
            combination: "weightedAverage",
            children: [
              { kind: "grade", name: "P1", weight: 0.3333 },
              { kind: "grade", name: "P2", weight: 0.3333 },
              { kind: "grade", name: "P3", weight: 0.3333 },
            ],
          },
          {
            kind: "grade",
            name: "Examen final",
            weight: 70,
            final_exam: true,
            minimum: { threshold: 4, consequence: "fails" },
          },
        ],
      },
    });
    assert.ok(!addFull.isError);
    assert.equal(JSON.parse(addFull.content[0].text).queued, true);
  });

  it("enforces security hardening: redirect_uri validation, rate limits, CORS scoping, origin checks, and malformed input guards", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-16T09:00:00Z");

    // 1. Unsafe redirect URIs rejected during DCR (including plaintext non-localhost http://).
    const badRedirects = [
      "http://evil.example.com/cb",
      "javascript:alert(1)",
      "data:text/html,<h1>hi</h1>",
      "file:///etc/passwd",
      "vbscript:msgbox(1)",
      "https://user:pass@claude.ai/cb",
      "https://claude.ai/cb#fragment",
    ];
    for (let i = 0; i < badRedirects.length; i++) {
      const r = await req(
        env,
        "/oauth/register",
        {
          method: "POST",
          headers: { "Content-Type": "application/json", "CF-Connecting-IP": `198.51.100.${i + 1}` },
          body: JSON.stringify({ client_name: "Bad", redirect_uris: [badRedirects[i]] }),
        },
        now,
      );
      assert.equal(r.status, 400, `Expected 400 for ${badRedirects[i]}`);
    }

    // Valid custom scheme + localhost http + https accepted.
    const goodDcr = await req(
      env,
      "/oauth/register",
      {
        method: "POST",
        headers: { "Content-Type": "application/json", "CF-Connecting-IP": "198.51.100.50" },
        body: JSON.stringify({
          client_name: "Cursor",
          redirect_uris: ["cursor://oauth/cb", "http://localhost:9999/cb", "https://claude.ai/cb"],
        }),
      },
      now,
    );
    assert.equal(goodDcr.status, 201);
    const { client_id: clientId } = (await goodDcr.json()) as { client_id: string };

    // 2. Cross-origin POST to /oauth/authorize rejected with 403; malformed body returns 400 (not 500).
    const xOrigin = await req(
      env,
      "/oauth/authorize",
      {
        method: "POST",
        headers: { Origin: "https://evil.example.com", "CF-Connecting-IP": "198.51.100.51" },
        body: new FormData(),
      },
      now,
    );
    assert.equal(xOrigin.status, 403);

    const badFormBody = await req(
      env,
      "/oauth/authorize",
      {
        method: "POST",
        headers: { "Content-Type": "application/json", "CF-Connecting-IP": "198.51.100.52" },
        body: "{not-form-data",
      },
      now,
    );
    assert.equal(badFormBody.status, 400);

    // 3. Rate limiting on POST /oauth/authorize blocks brute force after 60 attempts per IP.
    const challenge = await sha256Base64Url("rate-limit-pkce-verifier-123456");
    for (let attempt = 0; attempt < 60; attempt++) {
      const f = new FormData();
      f.set("client_id", clientId);
      f.set("redirect_uri", "https://claude.ai/cb");
      f.set("code_challenge", challenge);
      f.set("pairing_code", "AAAA-BBBB");
      const r = await req(
        env,
        "/oauth/authorize",
        { method: "POST", headers: { "CF-Connecting-IP": "203.0.113.10" }, body: f },
        now,
      );
      assert.equal(r.status, 400);
    }
    const fBlocked = new FormData();
    fBlocked.set("client_id", clientId);
    fBlocked.set("redirect_uri", "https://claude.ai/cb");
    fBlocked.set("code_challenge", challenge);
    fBlocked.set("pairing_code", "AAAA-BBBB");
    const rateLimited = await req(
      env,
      "/oauth/authorize",
      { method: "POST", headers: { "CF-Connecting-IP": "203.0.113.10" }, body: fBlocked },
      now,
    );
    assert.equal(rateLimited.status, 429);
    assert.ok(rateLimited.headers.get("Retry-After"));

    // 4. Rate limiting on POST /api/channels (100/hour per IP).
    for (let i = 0; i < 100; i++) {
      const ch = await req(
        env,
        "/api/channels",
        { method: "POST", headers: { "CF-Connecting-IP": "203.0.113.20" } },
        now,
      );
      assert.equal(ch.status, 201);
      // /api/* must NOT expose wildcard CORS.
      assert.equal(ch.headers.get("Access-Control-Allow-Origin"), null);
    }
    const ch11 = await req(
      env,
      "/api/channels",
      { method: "POST", headers: { "CF-Connecting-IP": "203.0.113.20" } },
      now,
    );
    assert.equal(ch11.status, 429);

    // 5. Malformed percent-encoding in path params returns 400 (not 500), and DELETE /mcp requires auth.
    assert.equal((await req(env, "/api/tokens/%ZZ", { method: "DELETE" }, now)).status, 400);
    assert.equal((await req(env, "/api/operations/%ZZ", { method: "POST" }, now)).status, 400);
    assert.equal((await req(env, "/mcp", { method: "DELETE" }, now)).status, 401);

    // 6. /mcp DOES expose CORS, and rejects oversized JSON-RPC batches (>20).
    const { writeToken } = (await (
      await req(env, "/api/channels", { method: "POST", headers: { "CF-Connecting-IP": "203.0.113.30" } }, now)
    ).json()) as { writeToken: string };
    const { token } = (await (
      await req(
        env,
        "/api/tokens",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${writeToken}`, "Content-Type": "application/json" },
          body: JSON.stringify({ name: "BatchTest" }),
        },
        now,
      )
    ).json()) as { token: string };
    const hugeBatch = Array.from({ length: 21 }, (_, idx) => ({ jsonrpc: "2.0", id: idx + 1, method: "ping" }));
    const batchRes = await req(
      env,
      "/mcp",
      {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify(hugeBatch),
      },
      now,
    );
    assert.equal(batchRes.status, 400);
    assert.equal(batchRes.headers.get("Access-Control-Allow-Origin"), "*");
  });

  it("enforces read-only vs read+write scopes, hides write tools when read-only, and throttles last_used_at", async () => {
    const env = createTestEnv();
    const t0 = new Date("2026-12-16T09:00:00Z");

    const { writeToken } = (await (await req(env, "/api/channels", { method: "POST" }, t0)).json()) as {
      writeToken: string;
    };
    const auth = { Authorization: `Bearer ${writeToken}` };
    await req(
      env,
      "/api/snapshot",
      { method: "PUT", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify(sampleSnapshot()) },
      t0,
    );

    // Read-only personal token: tools/list returns ONLY the 4 read tools and blocks writes.
    const roToken = (await (
      await req(
        env,
        "/api/tokens",
        {
          method: "POST",
          headers: { ...auth, "Content-Type": "application/json" },
          body: JSON.stringify({ name: "ReadOnlyAI", canWrite: false }),
        },
        t0,
      )
    ).json()) as { id: string; token: string; scope: string };
    assert.equal(roToken.scope, "read");

    const roTools = (await (
      await req(
        env,
        "/mcp",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${roToken.token}`, "Content-Type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
        },
        t0,
      )
    ).json()) as { result: { tools: Array<{ name: string }> } };
    assert.deepEqual(
      roTools.result.tools.map((t) => t.name),
      ["list_subjects", "get_subject", "upcoming_dates", "get_schedule"],
    );

    const blockedWrite = (await (
      await req(
        env,
        "/mcp",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${roToken.token}`, "Content-Type": "application/json" },
          body: JSON.stringify({
            jsonrpc: "2.0",
            id: 2,
            method: "tools/call",
            params: { name: "set_notes", arguments: { subject: "Estadística", text: "nope" } },
          }),
        },
        t0,
      )
    ).json()) as { result: { isError?: boolean; content: Array<{ text: string }> } };
    assert.equal(blockedWrite.result.isError, true);
    assert.match(blockedWrite.result.content[0].text, /can only read/i);

    // last_used_at is throttled: call 10s later does not update it; call 61s later does.
    const t10 = new Date(t0.getTime() + 10_000);
    await req(
      env,
      "/mcp",
      {
        method: "POST",
        headers: { Authorization: `Bearer ${roToken.token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 3, method: "ping" }),
      },
      t10,
    );
    const listAt10 = (await (await req(env, "/api/tokens", { headers: auth }, t10)).json()) as {
      tokens: Array<{ id: string; lastUsedAt: number }>;
    };
    assert.equal(listAt10.tokens[0].lastUsedAt, t0.getTime());

    const t61 = new Date(t0.getTime() + 61_000);
    await req(
      env,
      "/mcp",
      {
        method: "POST",
        headers: { Authorization: `Bearer ${roToken.token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 4, method: "ping" }),
      },
      t61,
    );
    const listAt61 = (await (await req(env, "/api/tokens", { headers: auth }, t61)).json()) as {
      tokens: Array<{ id: string; lastUsedAt: number }>;
    };
    assert.equal(listAt61.tokens[0].lastUsedAt, t61.getTime());

    // Turning allowsChanges: false also hides write tools from a read+write token.
    const rwToken = (await (
      await req(
        env,
        "/api/tokens",
        {
          method: "POST",
          headers: { ...auth, "Content-Type": "application/json" },
          body: JSON.stringify({ name: "FullAI", canWrite: true }),
        },
        t61,
      )
    ).json()) as { token: string };
    await req(
      env,
      "/api/snapshot",
      {
        method: "PUT",
        headers: { ...auth, "Content-Type": "application/json" },
        body: JSON.stringify({ ...sampleSnapshot(), allowsChanges: false }),
      },
      t61,
    );
    const hiddenTools = (await (
      await req(
        env,
        "/mcp",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${rwToken.token}`, "Content-Type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: 5, method: "tools/list" }),
        },
        t61,
      )
    ).json()) as { result: { tools: Array<{ name: string }> } };
    assert.equal(hiddenTools.result.tools.length, 4);
  });

  it("handles consolidated edit_evaluation / edit_schedule, Unicode formulas, bonus grades, timezone schedules, and strict validations", async () => {
    const env = createTestEnv();
    // 23:30 UTC on Monday Dec 14 = 00:30 CET on Tuesday Dec 15 in Europe/Madrid!
    const now = new Date("2026-12-14T23:30:00Z");

    const { writeToken } = (await (await req(env, "/api/channels", { method: "POST" }, now)).json()) as {
      writeToken: string;
    };
    const auth = { Authorization: `Bearer ${writeToken}` };
    const snap = sampleSnapshot();
    snap.timeZone = "Europe/Madrid";
    // Add a bonus node to Estructura de Computadores
    snap.courses[0].subjects[0].ordinary.evaluation.children!.push({
      id: "item-bonus",
      kind: "bonus",
      name: "Participación",
      scaleMax: 1,
      parentCap: 10,
    });
    await req(
      env,
      "/api/snapshot",
      { method: "PUT", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify(snap) },
      now,
    );
    const { token } = (await (
      await req(
        env,
        "/api/tokens",
        { method: "POST", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify({ name: "Claude" }) },
        now,
      )
    ).json()) as { token: string };

    const call = async (name: string, args: Record<string, unknown>) => {
      const res = await req(
        env,
        "/mcp",
        {
          method: "POST",
          headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
          body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
        },
        now,
      );
      return ((await res.json()) as { result: { content: Array<{ text: string }>; isError?: boolean } }).result;
    };

    // 1. Timezone-aware "hoy" at 23:30 UTC = Tuesday 2026-12-15 in Europe/Madrid (no classes on Tuesday).
    const todaySched = JSON.parse((await call("get_schedule", { day: "hoy" })).content[0].text);
    assert.equal(todaySched.date, "2026-12-15");
    assert.equal(todaySched.schedule.classes.length, 0);

    // 2. Exact date lookup resolves free days (2026-12-07 is Puente) and active weekday classes (2026-12-14 is Monday).
    const freeDaySched = JSON.parse((await call("get_schedule", { date: "2026-12-07" })).content[0].text);
    assert.equal(freeDaySched.schedule.isFreeDay, true);
    assert.equal(freeDaySched.schedule.freeDayName, "Puente");
    assert.equal(freeDaySched.schedule.classes.length, 0);

    const mondaySched = JSON.parse((await call("get_schedule", { date: "2026-12-14" })).content[0].text);
    assert.equal(mondaySched.schedule.classes.length, 1);
    assert.equal(mondaySched.schedule.classes[0].room, "Aula 2.1");

    // 3. Formula parser accepts Unicode ×, ÷, −, ';' args, and si(a >= b; x; y), and rejects commas as arg separators!
    const unicodeFormula = await call("edit_evaluation", {
      action: "update",
      subject: "Estadística",
      item: "Nota final",
      expression: "P + C + 0,1 × (8 − C) × F",
      dry_run: true,
    });
    assert.equal(unicodeFormula.isError, undefined);

    const siFormula = await call("edit_evaluation", {
      action: "update",
      subject: "Estadística",
      item: "Nota final",
      expression: "si(F >= 4; max(F; 0,4 × P + 0,6 × F); min(F; 4,5))",
      dry_run: true,
    });
    assert.equal(siFormula.isError, undefined);

    const badCommaFormula = await call("edit_evaluation", {
      action: "update",
      subject: "Estadística",
      item: "Nota final",
      expression: "max(P, F)",
    });
    assert.equal(badCommaFormula.isError, true);
    assert.match(badCommaFormula.content[0].text, /';'/);

    // 4. set_grade supports bonus items!
    const bonusGrade = await call("set_grade", {
      subject: "Estructura de Computadores",
      item: "Participación",
      value: 0.75,
    });
    assert.equal(bonusGrade.isError, undefined);

    // 5. set_date validates real calendar dates, end >= date, and routes isFinalExam leaf to sitting exam date.
    assert.equal((await call("set_date", { subject: "Estadística", date: "2026-02-31T99:99" })).isError, true);
    assert.equal(
      (await call("set_date", { subject: "Estadística", date: "2027-01-14T12:00", end: "2027-01-14T09:00" })).isError,
      true,
    );
    const examLeafDate = await call("set_date", {
      subject: "Estadística",
      item: "Examen final",
      date: "2027-01-20T09:00",
      end: "2027-01-20T12:00",
    });
    assert.equal(examLeafDate.isError, undefined);

    // 6. edit_schedule validates no-op change_class, missing class on day, and partial start_date > existing endDate.
    assert.equal(
      (await call("edit_schedule", { action: "change_class", subject: "Estadística", date: "2026-12-14" })).isError,
      true,
    );
    assert.equal(
      (await call("edit_schedule", {
        action: "change_class",
        subject: "Estadística",
        date: "2026-12-15",
        cancelled: true,
      })).isError,
      true,
    );
    assert.equal(
      (await call("edit_schedule", { action: "configure", start_date: "2027-02-01" })).isError,
      true,
    );
    const okCancel = await call("edit_schedule", {
      action: "change_class",
      subject: "Estadística",
      date: "2026-12-14",
      cancelled: true,
    });
    assert.equal(okCancel.isError, undefined);

    // 7. add_subject rejects duplicate flat item names.
    assert.equal(
      (await call("add_subject", {
        name: "Sistemas",
        year: 2,
        items: [{ name: "Parcial", weight: 50 }, { name: "parcial", weight: 50 }],
      })).isError,
      true,
    );

    // 8. Check queued operations translated to canonical Swift tool names and idempotent completion.
    const ops = (await (await req(env, "/api/operations", { headers: auth }, now)).json()) as {
      operations: Array<{ id: string; tool: string; args: Record<string, unknown> }>;
    };
    assert.deepEqual(
      ops.operations.map((o) => o.tool),
      ["set_grade", "set_date", "change_class"],
    );
    assert.equal(ops.operations[0].args.item, "Participación");
    assert.equal(ops.operations[0].args.outOf, 1);
    assert.equal(ops.operations[1].args.item, null); // final exam routed to sitting exam date

    const firstAck = await req(
      env,
      `/api/operations/${ops.operations[0].id}`,
      { method: "POST", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify({ status: "applied" }) },
      now,
    );
    assert.equal(firstAck.status, 200);
    // Second completion call is idempotent and does not overwrite applied -> failed.
    const secondAck = await req(
      env,
      `/api/operations/${ops.operations[0].id}`,
      { method: "POST", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify({ status: "failed" }) },
      now,
    );
    assert.equal(secondAck.status, 200);
    const secondAckBody = (await secondAck.json()) as { status: string };
    assert.equal(secondAckBody.status, "applied");
  });

  const CALLBACK = "https://claude.ai/api/mcp/auth_callback";
  const CLAUDE_ID = "https://claude.ai/oauth/mcp-client-metadata";
  const json = (body: unknown, headers: Record<string, string> = {}): RequestInit => ({
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
  });

  /** Answers the client's description instead of the network; returns how often it was read. */
  function stubMetadata(doc: unknown, status = 200): { calls: number; restore: () => void } {
    const original = globalThis.fetch;
    const stub = { calls: 0, restore: () => { globalThis.fetch = original; } };
    globalThis.fetch = (async () => {
      stub.calls++;
      return new Response(JSON.stringify(doc), { status });
    }) as typeof fetch;
    return stub;
  }

  async function makeChannel(env: Env, now: Date, snapshot: AISnapshot = sampleSnapshot()) {
    const { writeToken } = (await (await req(env, "/api/channels", { method: "POST" }, now)).json()) as { writeToken: string };
    const auth = { Authorization: `Bearer ${writeToken}` };
    await req(env, "/api/snapshot", { method: "PUT", headers: auth, body: JSON.stringify(snapshot) }, now);
    return auth;
  }

  async function openPage(env: Env, now: Date, headers: Record<string, string> = {}, redirect = CALLBACK) {
    const query = new URLSearchParams({
      response_type: "code", client_id: CLAUDE_ID, redirect_uri: redirect, state: "s&1",
      code_challenge: await sha256Base64Url("a-verifier-for-links"), code_challenge_method: "S256",
    });
    const res = await req(env, `/oauth/authorize?${query}`, { headers }, now);
    const html = await res.text();
    return {
      status: res.status,
      html,
      id: /data-id="([^"]+)"/.exec(html)?.[1] ?? "",
      secret: /data-secret="([^"]+)"/.exec(html)?.[1] ?? "",
      number: Number(/class="number">(\d+)</.exec(html)?.[1]),
    };
  }

  it("links an AI approved in the app, with the permission chosen there", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-23T10:00:00Z");
    const auth = await makeChannel(env, now);
    const metadata = stubMetadata({ client_id: CLAUDE_ID, client_name: "Claude", redirect_uris: [CALLBACK] });
    try {
      const page = await openPage(env, now, { "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0)" });
      assert.equal(page.status, 200);
      assert.ok(page.html.includes(`href="grade://link?id=${page.id}"`));
      assert.doesNotMatch(page.html, /<svg/);
      const poll = async (at = now) =>
        (await (await req(env, "/oauth/link/status", json({ id: page.id, secret: page.secret }), at)).json()) as { status: string; redirect?: string };
      assert.equal((await poll()).status, "pending");

      const seen = (await (await req(env, `/api/links/${page.id}`, {}, now)).json()) as { clientName: string; destination: string; choices: number[] };
      assert.equal(seen.clientName, "Claude");
      assert.equal(seen.destination, "claude.ai");
      assert.equal(new Set(seen.choices).size, 3);
      assert.ok(seen.choices.includes(page.number));

      // Only an app with a channel can answer, and only the page's own secret collects it.
      const answer = json({ approve: true, number: page.number, canWrite: false });
      assert.equal((await req(env, `/api/links/${page.id}`, answer, now)).status, 401);
      assert.equal((await req(env, `/api/links/${page.id}`, json({ approve: true, number: page.number, canWrite: false }, auth), now)).status, 200);
      // The app asking twice, because it didn't get the first answer, is still a yes.
      assert.equal((await req(env, `/api/links/${page.id}`, json({ approve: true, number: page.number, canWrite: false }, auth), now)).status, 200);
      const thief = (await (await req(env, "/oauth/link/status", json({ id: page.id, secret: "guess" }), now)).json()) as { status: string };
      assert.equal(thief.status, "expired");

      const done = await poll();
      assert.equal(done.status, "approved");
      const redirect = new URL(done.redirect!);
      assert.equal(redirect.origin + redirect.pathname, CALLBACK);
      assert.equal(redirect.searchParams.get("state"), "s&1");
      // Lost on the way, it can be collected again for a minute; afterwards nobody can.
      assert.equal((await poll()).status, "approved");
      assert.equal((await poll(new Date(now.getTime() + 61_000))).status, "expired");

      const token = (await (await req(env, "/oauth/token", {
        method: "POST",
        body: new URLSearchParams({
          grant_type: "authorization_code", code: redirect.searchParams.get("code")!, redirect_uri: CALLBACK,
          client_id: CLAUDE_ID, code_verifier: "a-verifier-for-links",
        }),
      }, now)).json()) as { access_token: string; scope: string };
      assert.equal(token.scope, "read");
      assert.ok(token.access_token.startsWith("grt_"));

      // The description is kept for a day, and read again after it.
      await openPage(env, now);
      assert.equal(metadata.calls, 1);
      await openPage(env, new Date(now.getTime() + 25 * 3_600_000));
      assert.equal(metadata.calls, 2);
    } finally {
      metadata.restore();
    }
  });

  it("turns a link request down for a wrong number, a refusal or once it's old", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-23T10:00:00Z");
    const auth = await makeChannel(env, now);
    const metadata = stubMetadata({ client_id: CLAUDE_ID, client_name: "<b>Claude</b>", redirect_uris: [CALLBACK] });
    try {
      const status = async (page: { id: string; secret: string }, at = now) =>
        ((await (await req(env, "/oauth/link/status", json({ id: page.id, secret: page.secret }), at)).json()) as { status: string }).status;

      const wrong = await openPage(env, now);
      assert.doesNotMatch(wrong.html, /<b>Claude/);
      assert.match(wrong.html, /<svg class="qr"/);
      assert.equal((await req(env, `/api/links/${wrong.id}`, json({ approve: true, number: wrong.number + 1, canWrite: true }, auth), now)).status, 409);
      assert.equal(await status(wrong), "denied");
      assert.equal((await req(env, `/api/links/${wrong.id}`, json({ approve: true, number: wrong.number, canWrite: true }, auth), now)).status, 404);

      const refused = await openPage(env, now);
      assert.equal((await req(env, `/api/links/${refused.id}`, json({ approve: false }, auth), now)).status, 200);
      assert.equal(await status(refused), "denied");

      // Whoever never turned the connector on can say no too.
      const stranger = await openPage(env, now);
      assert.equal((await req(env, `/api/links/${stranger.id}`, json({ approve: false }), now)).status, 200);
      assert.equal(await status(stranger), "denied");

      const old = await openPage(env, now);
      const later = new Date(now.getTime() + 11 * 60_000);
      assert.equal((await req(env, `/api/links/${old.id}`, {}, later)).status, 404);
      assert.equal(await status(old, later), "expired");
    } finally {
      metadata.restore();
    }
  });

  it("accepts clients known by their description only when it says so", async () => {
    const now = new Date("2026-12-23T10:00:00Z");
    const open = async (doc: unknown, redirect: string, status = 200) => {
      const metadata = stubMetadata(doc, status);
      try {
        return (await openPage(createTestEnv(), now, {}, redirect)).status;
      } finally {
        metadata.restore();
      }
    };
    const local = { client_id: CLAUDE_ID, client_name: "Claude Code", redirect_uris: ["http://localhost/callback", "http://127.0.0.1/callback"] };
    assert.equal(await open(local, "http://localhost:3118/callback"), 200);
    assert.equal(await open(local, "http://127.0.0.1:5000/callback"), 200);
    assert.equal(await open(local, "http://localhost:3118/other"), 400);
    assert.equal(await open(local, "https://evil.example/callback"), 400);
    assert.equal(await open({ ...local, client_id: "https://evil.example/x" }, "http://localhost/callback"), 400);
    assert.equal(await open(local, "http://localhost/callback", 302), 400);
    for (const id of ["https://127.0.0.1/x", "https://[::1]/x", "https://db.internal/x", "https://claude.ai", "http://claude.ai/x", "https://claude.ai:8443/x"]) {
      assert.equal(isMetadataClientId(id), false, id);
    }
    // Only a port on this computer may differ.
    assert.equal(matchesRedirectUri("https://claude.ai/cb", "https://claude.ai:444/cb"), false);
  });

  it("lets the app change a connection's permission, taking back what it had asked for", async () => {
    const env = createTestEnv();
    const now = new Date("2026-12-23T10:00:00Z");
    const auth = await makeChannel(env, now);
    const created = (await (await req(env, "/api/tokens", json({ name: "Claude" }, auth), now)).json()) as { id: string; token: string };
    const bearer = { Authorization: `Bearer ${created.token}` };
    const note = () => req(env, "/mcp", json({
      jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "set_notes", arguments: { subject: "Estadística", text: "hi" } },
    }, bearer), now).then((r) => r.json()) as Promise<{ result: { isError?: boolean } }>;
    const waiting = async () =>
      ((await (await req(env, "/api/operations", { headers: auth }, now)).json()) as { operations: unknown[] }).operations.length;
    const patch = (canWrite: unknown) => req(env, `/api/tokens/${created.id}`, { ...json({ canWrite }, auth), method: "PATCH" }, now);

    await note();
    assert.equal(await waiting(), 1);
    assert.equal((await patch(false)).status, 200);
    assert.equal(await waiting(), 0);
    assert.equal((await note()).result.isError, true);
    assert.equal((await patch("yes")).status, 400);
    assert.equal((await patch(true)).status, 200);
    assert.ok(!(await note()).result.isError);
    await req(env, `/api/tokens/${created.id}`, { method: "DELETE", headers: auth }, now);
    assert.equal(await waiting(), 0);

    // A code made for reading only gives a connection that only reads.
    const { code } = (await (await req(env, "/api/pair", json({ canWrite: false }, auth), now)).json()) as { code: string };
    const metadata = stubMetadata({ client_id: CLAUDE_ID, client_name: "Claude", redirect_uris: [CALLBACK] });
    try {
      const form = new FormData();
      const verifier = "typed-code-verifier";
      for (const [key, value] of Object.entries({
        client_id: CLAUDE_ID, redirect_uri: CALLBACK, code_challenge: await sha256Base64Url(verifier), pairing_code: code,
      })) form.set(key, value);
      const res = await req(env, "/oauth/authorize", { method: "POST", body: form }, now);
      const authCode = new URL(res.headers.get("Location")!).searchParams.get("code")!;
      const token = (await (await req(env, "/oauth/token", {
        method: "POST",
        body: new URLSearchParams({ grant_type: "authorization_code", code: authCode, redirect_uri: CALLBACK, client_id: CLAUDE_ID, code_verifier: verifier }),
      }, now)).json()) as { scope: string };
      assert.equal(token.scope, "read");
    } finally {
      metadata.restore();
    }
  });

  it("offers the timetable only to versions of Grade that have it, and titles every tool", async () => {
    const now = new Date("2026-12-23T10:00:00Z");
    const toolsFor = async (change: Partial<AISnapshot>) => {
      const env = createTestEnv();
      const auth = await makeChannel(env, now, { ...sampleSnapshot(), ...change });
      const { token } = (await (await req(env, "/api/tokens", json({ name: "AI" }, auth), now)).json()) as { token: string };
      const call = async (method: string, params = {}) =>
        ((await (await req(env, "/mcp", json({ jsonrpc: "2.0", id: 1, method, params }, { Authorization: `Bearer ${token}` }), now)).json()) as { result: any }).result;
      const { tools } = await call("tools/list");
      for (const tool of tools) {
        assert.ok(tool.title && tool.annotations.title === tool.title, tool.name);
        assert.equal(typeof tool.annotations.readOnlyHint, "boolean");
      }
      return { names: tools.map((t: { name: string }) => t.name), instructions: (await call("initialize")).instructions as string, call };
    };

    const beta = await toolsFor({});
    assert.ok(beta.names.includes("get_schedule") && beta.names.includes("edit_schedule"));

    const release = await toolsFor({ schedules: [], editsSchedule: false });
    assert.ok(!release.names.includes("get_schedule") && !release.names.includes("edit_schedule"));
    assert.doesNotMatch(release.instructions, /schedule/);
    const refused = await release.call("tools/call", { name: "add_class", arguments: { subject: "X", weekday: "lunes", start: "09:00", end: "10:00" } });
    assert.equal(refused.isError, true);
    assert.match(refused.content[0].text, /no class timetable/);
  });

  it("brings an existing database to the same tables as a new one", () => {
    const read = (name: string) => readFileSync(new URL(`../${name}`, import.meta.url), "utf8");
    const columns = (db: DatabaseSync) =>
      Object.fromEntries(
        ["channels", "pairing_codes", "operations", "oauth_clients", "link_requests"].map((table) => [
          table,
          (db.prepare(`SELECT name FROM pragma_table_info('${table}') ORDER BY name`).all() as Array<{ name: string }>).map((c) => c.name),
        ]),
      );
    const fresh = new DatabaseSync(":memory:");
    fresh.exec(SCHEMA_SQL);
    const old = new DatabaseSync(":memory:");
    old.exec(`CREATE TABLE channels (id TEXT PRIMARY KEY, write_token_hash TEXT, snapshot_json TEXT, allows_changes INTEGER, updated_at INTEGER, created_at INTEGER);
      CREATE TABLE pairing_codes (code_hash TEXT, channel_id TEXT, expires_at INTEGER, created_at INTEGER);
      CREATE TABLE oauth_clients (client_id TEXT PRIMARY KEY, client_name TEXT, redirect_uris TEXT, created_at INTEGER);
      CREATE TABLE operations (id TEXT, channel_id TEXT, tool TEXT, args_json TEXT, summary TEXT, client_name TEXT, status TEXT, message TEXT, created_at INTEGER, applied_at INTEGER);`);
    old.exec(read("migrations/0005_link_requests.sql"));
    old.exec(read("migrations/0006_operation_lease.sql"));
    assert.deepEqual(columns(old), columns(fresh));
  });

  // MARK: - Changes that build on others still waiting

  const NOW = new Date("2026-12-30T10:00:00Z");
  const PHYSICS = "AAAAAAAA-0000-0000-0000-000000000001";
  const LAB = "AAAAAAAA-0000-0000-0000-0000000000A1";
  const FINAL = "AAAAAAAA-0000-0000-0000-0000000000A2";

  /** A subject with ids, an extraordinary sitting that carries a grade over, and dates that last. */
  function physicsSnapshot(change: Partial<AISnapshot> = {}): AISnapshot {
    const snapshot = sampleSnapshot();
    const sitting = (session: "ordinary" | "extraordinary", label: string) => ({
      session, label, isNotPresented: false, worst: 0, best: 10, threshold: 5, status: "possible" as const,
      enteredCount: 1, leafCount: 2, isComplete: false, verdict: "En juego",
      ...(session === "ordinary" ? { examDate: "2027-01-20T09:00:00Z", examEndDate: "2027-01-20T11:30:00Z" } : {}),
      evaluation: {
        id: "root", kind: "group" as const, name: "Nota final", combination: "weightedAverage",
        children: [
          {
            id: LAB, kind: "grade" as const, name: "Prácticas", weight: 0.4, scaleMax: 10,
            grade: { value: 8, outOf: 10, normalized: 8, carriedOver: session === "extraordinary", locked: session === "extraordinary" },
          },
          { id: FINAL, kind: "grade" as const, name: "Examen final", weight: 0.6, scaleMax: 10, isFinalExam: true },
        ],
      },
    });
    snapshot.courses[1].subjects.push({
      ...structuredClone(snapshot.courses[1].subjects[0]),
      id: PHYSICS, name: "Física", annotations: "",
      ordinary: sitting("ordinary", "Ordinaria"),
      extraordinary: sitting("extraordinary", "Extraordinaria"),
      hasOwnExtraordinary: false,
    });
    return { ...snapshot, timeZone: "Europe/Madrid", chainsChanges: true, ...change };
  }

  async function connected(snapshot: AISnapshot = physicsSnapshot()) {
    const env = createTestEnv();
    const auth = await makeChannel(env, NOW, snapshot);
    const { token } = (await (await req(env, "/api/tokens", json({ name: "IA" }, auth), NOW)).json()) as { token: string };
    const rpc = async (body: unknown) => req(env, "/mcp", json(body, { Authorization: `Bearer ${token}` }), NOW);
    const call = async (name: string, args: Record<string, unknown> = {}) => {
      const { result } = (await (await rpc({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } })).json()) as {
        result: { isError?: boolean; content: Array<{ text: string }> };
      };
      const text = result.content[0].text;
      return result.isError ? { error: text } : JSON.parse(text);
    };
    const poll = async (device?: string, at = NOW) =>
      ((await (await req(env, "/api/operations", { headers: { ...auth, ...(device ? { "X-Grade-Device": device } : {}) } }, at)).json()) as {
        operations: Array<{ id: string; tool: string; args: Record<string, any>; summary: string }>;
      }).operations;
    const ack = (id: string, device?: string, at = NOW) =>
      req(env, `/api/operations/${id}`, json({ status: "applied" }, { ...auth, ...(device ? { "X-Grade-Device": device } : {}) }), at);
    const publish = (next: AISnapshot) => req(env, "/api/snapshot", { method: "PUT", headers: auth, body: JSON.stringify(next) }, NOW);
    return { env, auth, rpc, call, poll, ack, publish };
  }

  it("lets a subject just added be changed before Grade opens", async () => {
    const { call, poll } = await connected();
    const added = await call("add_subject", {
      name: "Redes", year: 2, term: 2, credits: 6,
      evaluation: { kind: "group", name: "Nota final", children: [
        { id: "ex", kind: "grade", name: "Examen", weight: 60, is_final_exam: true },
        { id: "lab", kind: "grade", name: "Laboratorio", weight: 40, minimum: { threshold: 4, consequence: "everything_goes_to", target: "ex" } },
      ] },
    });
    assert.ok(added.queued, added.error);
    assert.match((await call("add_subject", { name: "redes", year: 2, credits: 6 })).error, /already queued/);

    assert.ok((await call("set_grade", { subject: "Redes", item: "Laboratorio", value: 7.5 })).queued);
    assert.ok((await call("set_date", { subject: "Redes", item: "Examen", date: "2027-06-01T10:00", end: "2027-06-01T12:00" })).queued);
    assert.ok((await call("set_notes", { subject: "Redes", text: "Aula 3" })).queued);
    const item = await call("edit_evaluation", {
      action: "add", subject: "Redes", item: { kind: "grade", name: "Test", weight: 20 }, rebalance: true,
    });
    assert.ok(item.queued, item.error);
    assert.ok((await call("set_grade", { subject: "Redes", item: "Test", value: 9 })).queued);
    assert.ok((await call("edit_evaluation", { action: "update", subject: "Redes", item: "Test", name: "Test 1" })).queued);
    assert.match((await call("set_grade", { subject: "Redes", item: "Test", value: 4 })).change, /Test 1/);

    const waiting = await poll();
    const [first] = waiting;
    assert.equal(first.id, added.id);
    assert.equal(first.args.term, 4);
    // Ids the AI made up become ones the app can keep, and what pointed at them follows.
    const [exam, lab] = first.args.evaluation.children;
    assert.match(exam.id, /^[0-9A-F-]{36}$/);
    assert.equal(lab.minimum.target, exam.id);
    for (const { args } of waiting.slice(1)) assert.equal(args.subjectID, added.id);
    assert.equal(waiting[4].args.addItem.siblingWeights[lab.id], 0.32);

    const detail = await call("get_subject", { subject: "redes" });
    assert.equal(detail.queued, true);
    assert.equal(detail.pendingChanges.length, waiting.length);
    const test = detail.ordinary.evaluation.children.find((c: { name: string }) => c.name === "Test 1");
    assert.equal(test.grade.value, 4);
    assert.equal(detail.ordinary.evaluation.children[0].date, "2027-06-01T10:00+02:00");
    assert.equal((await call("list_subjects")).pendingChanges.length, waiting.length);
  });

  it("says what to do when an older Grade can't follow a subject that's waiting", async () => {
    const { call, poll } = await connected(physicsSnapshot({ chainsChanges: undefined }));
    assert.ok((await call("add_subject", { name: "Redes", year: 2, credits: 6 })).queued);
    assert.match((await call("set_grade", { subject: "Redes", item: "Examen", value: 7 })).error, /queued.*don't retry.*open Grade/s);
    assert.equal((await poll()).length, 1);
    // A subject that already exists can be changed several times, whatever the version.
    assert.ok((await call("edit_evaluation", { action: "add", subject: "Física", item: { kind: "grade", name: "Test", weight: 10 }, rebalance: true })).queued);
    assert.ok((await call("set_grade", { subject: "Física", item: "Test", value: 7 })).queued);
  });

  it("shows waiting changes next to the current figures", async () => {
    const { call } = await connected();
    await call("set_grade", { subject: "Física", item: "Examen final", value: 6.5 });
    const detail = await call("get_subject", { subject: "Física" });
    assert.match(detail.pendingChanges[0].change, /6,5/);
    assert.equal(detail.ordinary.evaluation.children[1].grade, undefined);
    assert.equal(detail.afterPendingChanges.ordinary.evaluation.children[1].grade.value, 6.5);
    assert.equal((await call("get_subject", { subject: "Estadística" })).pendingChanges, undefined);
  });

  it("counts a change once while it's both published and waiting", async () => {
    const { call, publish } = await connected();
    const added = await call("add_subject", { name: "Redes", year: 2, credits: 6 });
    const next = physicsSnapshot();
    next.courses[1].subjects.push({ ...structuredClone(next.courses[1].subjects[1]), id: added.id.toUpperCase(), name: "Redes" });
    await publish(next);
    assert.ok((await call("set_grade", { subject: "Redes", item: "Examen final", value: 7 })).queued);
    const detail = await call("get_subject", { subject: "Redes" });
    assert.equal(detail.queued, undefined);
    assert.equal(detail.pendingChanges.length, 2);
  });

  it("queues the same change once, and again after another", async () => {
    const { call, poll } = await connected();
    const first = await call("set_grade", { subject: "Física", item: "Examen final", value: 5 });
    const again = await call("set_grade", { subject: "Física", item: "Examen final", value: 5 });
    assert.equal(again.id, first.id);
    assert.equal(again.alreadyQueued, true);
    await call("set_grade", { subject: "Física", item: "Examen final", value: 6 });
    await call("set_grade", { subject: "Física", item: "Examen final", value: 5 });
    assert.equal((await poll()).length, 3);
  });

  it("gives waiting changes to one device at a time", async () => {
    const { call, poll, ack } = await connected();
    const at = (seconds: number) => new Date(NOW.getTime() + seconds * 1000);
    assert.equal((await poll("mac")).length, 0);
    await call("set_grade", { subject: "Física", item: "Examen final", value: 5 });
    await call("set_notes", { subject: "Física", text: "Hola" });

    const [first, second] = await poll("phone");
    assert.equal((await poll("mac", at(5))).length, 0);
    assert.equal((await poll("phone", at(5))).length, 2);
    // Each one applied keeps the turn a little longer, so it reaches the other devices first.
    assert.equal((await ack(first.id, "phone", at(40))).status, 200);
    assert.equal((await poll("mac", at(60))).length, 0);
    assert.deepEqual((await poll("mac", at(86))).map((o) => o.id), [second.id]);
    assert.equal((await poll("phone", at(90))).length, 0);
    // One that applied it before losing the turn can still say so.
    assert.equal((await ack(second.id, "phone", at(91))).status, 200);
  });

  it("keeps an exam's length when it moves and takes the dates it gives out", async () => {
    const { call, poll } = await connected();
    const listed = (await call("list_subjects", { year: 2 })).subjects.find((s: { name: string }) => s.name === "Física");
    assert.equal(listed.examDate, "2027-01-20T10:00+01:00");
    assert.match((await call("set_date", { subject: "Física", date: "2027-07-01T16:00" })).change, /el 01\/07\/2027 de 16:00 a 18:30$/);
    // Moved again before Grade opens, it still lasts the same.
    assert.match((await call("set_date", { subject: "Física", date: "2027-07-02T09:00" })).change, /de 09:00 a 11:30$/);
    await call("set_date", { subject: "Física", date: "2027-07-02T09:00", end: null });
    await call("set_date", { subject: "Física", date: "2027-07-03T08:00:00Z" });
    const waiting = await poll();
    assert.equal(waiting[2].args.end, null);
    assert.equal(waiting[3].args.date, "2027-07-03T10:00");
    assert.match((await call("set_date", { subject: "Física", date: "2027-02-30" })).error, /date/);
    assert.match((await call("set_date", { subject: "Estadística", sitting: "extraordinary", date: "2027-07-02" })).error, /extraordinary/);
  });

  it("explains grades that can't be set in the extraordinary sitting", async () => {
    const { call } = await connected();
    assert.match((await call("set_grade", { subject: "Física", item: "Prácticas", value: 9, sitting: "extraordinary" })).error, /can't be retaken/);
    const improvable = physicsSnapshot();
    improvable.courses[1].subjects[1].extraordinary!.evaluation.children![0].grade!.locked = false;
    const other = await connected(improvable);
    assert.match((await other.call("set_grade", { subject: "Física", item: "Prácticas", value: null, sitting: "extraordinary" })).error, /no grade of its own/);
    assert.ok((await other.call("set_grade", { subject: "Física", item: "Prácticas", value: 9, sitting: "extraordinary" })).queued);
  });

  it("asks which one when a name fits several", async () => {
    const snapshot = physicsSnapshot();
    const copy = structuredClone(snapshot.courses[1].subjects[1]);
    snapshot.courses[1].subjects.push({ ...copy, id: "AAAAAAAA-0000-0000-0000-000000000002", name: "Física II" });
    snapshot.courses[0].subjects.push({ ...copy, id: "AAAAAAAA-0000-0000-0000-000000000003", name: "Física II" });
    const { call } = await connected(snapshot);
    assert.equal((await call("get_subject", { subject: "física" })).name, "Física");
    for (const tool of ["get_subject", "set_notes"]) {
      const { error } = await call(tool, { subject: "física ii", text: "x" });
      assert.match(error, /Multiple subjects.*000000000002.*|Multiple subjects.*000000000003/);
      assert.match((await call(tool, { subject: "fís", text: "x" })).error, /Multiple subjects/);
    }
    assert.ok((await call("set_notes", { subject: "AAAAAAAA-0000-0000-0000-000000000002", text: "x" })).queued);
    assert.match((await call("set_grade", { subject: "Física", item: "a", value: 5 })).error, /Several items.*Prácticas, Examen final/);
    assert.match((await call("set_grade", { subject: "Física", item: "Nota final", value: 5 })).error, /is a group/);
  });

  it("checks what a new subject says", async () => {
    const { call, poll } = await connected();
    const add = (more: Record<string, unknown>) => call("add_subject", { name: "Redes", year: 2, credits: 6, ...more });
    assert.match((await add({ term: 5 })).error, /1 to 2.*3 to 4/);
    assert.match((await add({ items: "Examen" })).error, /must be an array/);
    assert.match((await add({ items: [null] })).error, /must be an object/);
    assert.match((await add({ items: [{ name: "Examen", weight: 100, kind: "oral" }] })).error, /kind/);
    assert.match((await call("set_notes", { subject: "Física", text: "x".repeat(5001) })).error, /5001/);
    assert.ok((await add({ term: 3 })).queued);
    assert.equal((await poll())[0].args.term, 3);
  });

  it("refuses evaluation changes that could mean two things or lead nowhere", async () => {
    const { call, poll } = await connected();
    const edit = (action: string, args: Record<string, unknown>) => call("edit_evaluation", { action, subject: "Física", ...args });
    assert.match((await edit("update", { item: "Prácticas", weight: 1, rebalance: true })).error, /1%.*100%/);
    assert.match((await edit("replace", {
      evaluation: { kind: "group", name: "Nota final", children: [
        { id: LAB, kind: "grade", name: "A", weight: 50 }, { id: LAB, kind: "grade", name: "B", weight: 50 },
      ] },
    })).error, /Two items have the id/);
    assert.match((await edit("replace", {
      evaluation: { kind: "grade", name: "Todo", minimum: { threshold: 4, consequence: "weight_goes_to", target: "X" } },
    })).error, /whole evaluation|sibling/);

    // Weights given for some and the rest shared out as they were.
    await edit("add", { item: { kind: "grade", name: "Test", weight: 20 }, rebalance: true });
    const change = await edit("update", { item: "Test", weight: 10, rebalance: true, sibling_weights: { "Prácticas": 30 } });
    assert.match(change.change, /peso 10 %/);
    const waiting = await poll();
    assert.deepEqual(waiting[1].args.updateItem.siblingWeights, { [LAB]: 0.3, [FINAL]: 0.6 });

    const gone = await edit("remove", { item: "Prácticas", rebalance: true, sitting: "extraordinary", dry_run: true });
    // The grade it shows there is the ordinary one, which stays.
    assert.deepEqual(gone.lostGrades ?? [], []);
  });

  it("keeps grades by name when an evaluation comes back without ids", async () => {
    const { call, poll } = await connected();
    await call("add_subject", { name: "Redes", year: 2, credits: 6 });
    await call("set_grade", { subject: "Redes", item: "Examen", value: 7 });
    const replace = (children: unknown[]) => call("edit_evaluation", {
      action: "replace", subject: "Redes", evaluation: { kind: "group", name: "Nota", children },
    });
    const kept = await replace([{ kind: "grade", name: "Examen", weight: 60 }, { kind: "grade", name: "Lab", weight: 40 }]);
    assert.deepEqual(kept.lostGrades ?? [], []);
    assert.match((await poll())[0].args.items[0].id, /^[0-9A-F-]{36}$/);
    const after = (await call("get_subject", { subject: "Redes" })).ordinary.evaluation.children;
    assert.equal(after[0].grade.value, 7);
    const renamed = await replace([{ kind: "grade", name: "Final", weight: 60, id: after[0].id }, { kind: "grade", name: "Examen", weight: 40 }]);
    assert.deepEqual(renamed.lostGrades ?? [], []);
    const last = (await call("get_subject", { subject: "Redes" })).ordinary.evaluation.children;
    assert.equal(last[0].grade.value, 7);
    assert.equal(last[1].grade, undefined);
  });

  it("follows edits of one sitting without touching the other", async () => {
    const { call } = await connected();
    const edit = (args: Record<string, unknown>) => call("edit_evaluation", { action: "update", subject: "Física", ...args });
    await edit({ item: "Examen final", name: "Examen de julio", sitting: "extraordinary" });
    await edit({ item: "Examen final", name: "Examen de enero" });
    const after = (await call("get_subject", { subject: "Física" })).afterPendingChanges;
    assert.equal(after.ordinary.evaluation.children[1].name, "Examen de enero");
    assert.equal(after.extraordinary.evaluation.children[1].name, "Examen de julio");
    assert.ok((await call("set_grade", { subject: "Física", item: "Examen de julio", value: 5, sitting: "extraordinary" })).queued);
    assert.match((await call("set_grade", { subject: "Física", item: "Examen de julio", value: 5 })).error, /no item/);
  });

  it("does nothing for calls nobody waits for, and answers when something breaks", async () => {
    const { env, rpc, poll } = await connected();
    const params = { name: "set_notes", arguments: { subject: "Física", text: "x" } };
    assert.equal((await rpc({ jsonrpc: "2.0", method: "tools/call", params })).status, 202);
    assert.equal((await poll()).length, 0);
    const init = (await (await rpc({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2099-01-01" } })).json()) as any;
    assert.equal(init.result.protocolVersion, "2025-06-18");

    const prepare = env.DB.prepare.bind(env.DB);
    env.DB.prepare = (query) => {
      if (query.includes("INSERT INTO operations")) throw new Error("D1 is down");
      return prepare(query);
    };
    const original = console.error;
    console.error = () => {};
    try {
      const broken = (await (await rpc({ jsonrpc: "2.0", id: 7, method: "tools/call", params })).json()) as any;
      assert.equal(broken.id, 7);
      assert.match(broken.error.message, /Try again/);
    } finally {
      console.error = original;
    }
  });

  it("keeps the newest connections of an AI that links over and over", async () => {
    const env = createTestEnv();
    const auth = await makeChannel(env, NOW);
    const metadata = stubMetadata({ client_id: CLAUDE_ID, client_name: "Claude", redirect_uris: [CALLBACK] });
    try {
      for (let i = 0; i < 52; i++) {
        const at = new Date(NOW.getTime() + i * 3_600_000);
        const page = await openPage(env, at);
        await req(env, `/api/links/${page.id}`, json({ approve: true, number: page.number, canWrite: true }, auth), at);
        const { redirect } = (await (await req(env, "/oauth/link/status", json({ id: page.id, secret: page.secret }), at)).json()) as { redirect: string };
        const res = await req(env, "/oauth/token", {
          method: "POST",
          body: new URLSearchParams({
            grant_type: "authorization_code", code: new URL(redirect).searchParams.get("code")!, redirect_uri: CALLBACK,
            client_id: CLAUDE_ID, code_verifier: "a-verifier-for-links",
          }),
        }, at);
        assert.equal(res.status, 200);
      }
      const { tokens } = (await (await req(env, "/api/tokens", { headers: auth }, NOW)).json()) as { tokens: Array<{ createdAt: number }> };
      assert.equal(tokens.length, 50);
      assert.ok(tokens.every((t) => t.createdAt >= NOW.getTime() + 2 * 3_600_000));
      // They don't take the room of the keys made by hand.
      assert.equal((await req(env, "/api/tokens", json({ name: "Mía" }, auth), NOW)).status, 201);
    } finally {
      metadata.restore();
    }
  });
});
