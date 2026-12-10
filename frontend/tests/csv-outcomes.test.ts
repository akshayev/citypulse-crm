import { describe, expect, it } from "vitest";
import { escapeCsvCell, rowsToCsv } from "@/lib/csv";
import { OUTCOMES, lostReasonLabel, outcomeLabel, suggestedStage } from "@/lib/leads/outcomes";

describe("CSV export", () => {
  it("quotes commas, quotes and new lines", () => {
    expect(escapeCsvCell('He said "hi", ok')).toBe('"He said ""hi"", ok"');
    expect(escapeCsvCell("two\nlines")).toBe('"two\nlines"');
    expect(escapeCsvCell(["a", "b"])).toBe("a; b");
    expect(escapeCsvCell(null)).toBe("");
  });

  it("defuses spreadsheet formulas", () => {
    for (const v of ["=1+1", "+91", "-2", "@cmd"]) expect(escapeCsvCell(v)).toBe(`'${v}`);
    expect(escapeCsvCell('=HYPERLINK("x")')).toBe(`"'=HYPERLINK(""x"")"`);
  });

  it("joins rows with CRLF", () => {
    expect(rowsToCsv(["a", "b"], [[1, 2]])).toBe("a,b\r\n1,2");
  });
});

describe("call outcomes", () => {
  const call = (id: string) => OUTCOMES.call.find((o) => o.id === id);

  it("labels what happened", () => {
    expect(outcomeLabel("call:no_answer")).toBe("Call: No answer");
    expect(outcomeLabel(null)).toBeNull();
    expect(lostReasonLabel("do_not_contact")).toBe("Asked not to be contacted");
    expect(lostReasonLabel("???")).toBe("—");
  });

  it("moves leads forward or to Lost, never backwards", () => {
    expect(suggestedStage("new", call("no_answer"))).toBe("contacted");
    expect(suggestedStage("proposal", call("interested"))).toBe("proposal");
    expect(suggestedStage("contacted", call("meeting_booked"))).toBe("negotiating");
    expect(suggestedStage("negotiating", call("not_interested"))).toBe("lost");
    expect(suggestedStage("won", call("interested"))).toBe("won");
  });
});
