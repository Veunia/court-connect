import { describe, expect, test } from "bun:test";
import { signupFeedback, type SignupAction } from "../../src/lib/signup-feedback";

const ACTIONS: SignupAction[] = ["join", "leave", "join_waitlist", "leave_waitlist"];

const REFUSALS = [
  "finished",
  "full",
  "cancelled",
  "not_found",
  "forbidden",
  "email_unconfirmed",
  "unauthenticated",
  "already_signed_up",
];

describe("signupFeedback", () => {
  test("une session terminée affiche un message clair, jamais une confirmation", () => {
    expect(signupFeedback("join", { status: "finished" })).toEqual({
      tone: "error",
      message: "Cette session est déjà terminée.",
    });
  });

  for (const action of ACTIONS) {
    for (const status of REFUSALS) {
      test(`${action} : « ${status} » est une erreur`, () => {
        expect(signupFeedback(action, { status }).tone).toBe("error");
      });
    }

    test(`${action} : une réponse vide ou inconnue n'est jamais une confirmation`, () => {
      for (const result of [null, undefined, {}, { status: "statut_futur" }]) {
        expect(signupFeedback(action, result).tone).not.toBe("success");
      }
    });
  }

  test("les vraies réussites restent confirmées", () => {
    expect(signupFeedback("join", { status: "joined" })).toEqual({
      tone: "success",
      message: "Inscription confirmée !",
    });
    expect(signupFeedback("leave", { status: "left" })).toEqual({
      tone: "success",
      message: "Tu n'es plus inscrit.",
    });
    expect(signupFeedback("join_waitlist", { status: "joined" }).message).toBe(
      "Une place s'est libérée : tu es inscrit !",
    );
    expect(signupFeedback("join_waitlist", { status: "waitlisted", position: 2 }).tone).toBe(
      "success",
    );
    expect(signupFeedback("leave_waitlist", { status: "left" }).message).toBe(
      "Tu as quitté la liste d'attente.",
    );
  });

  test("une réponse d'inscription ne confirme pas une désinscription", () => {
    expect(signupFeedback("leave", { status: "joined" }).tone).not.toBe("success");
    expect(signupFeedback("join", { status: "left" }).tone).not.toBe("success");
  });
});
