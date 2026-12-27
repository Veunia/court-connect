export type SignupAction = "join" | "leave" | "join_waitlist" | "leave_waitlist";

export type SignupFeedback = { tone: "success" | "error" | "info"; message: string };

type Answer = { status?: string; position?: number } | null | undefined;

/** Messages d'erreur explicites plutôt qu'un message fourre-tout. */
const REFUSALS = new Map<string | undefined, string>([
  ["finished", "Cette session est déjà terminée."],
  ["full", "Session complète : rejoins la liste d'attente."],
  ["cancelled", "Cette session a été annulée."],
  ["email_unconfirmed", "Confirme ton adresse email pour t'inscrire."],
  ["forbidden", "Tu n'es plus membre du club de cette session."],
  ["not_found", "Cette session n'existe plus."],
  ["unauthenticated", "Reconnecte-toi pour t'inscrire."],
  ["already_signed_up", "Tu es déjà inscrit à cette session."],
]);

function successMessage(action: SignupAction, answer: Answer): string | null {
  const status = answer?.status;
  switch (action) {
    case "join":
      if (status === "joined") return "Inscription confirmée !";
      if (status === "waitlisted")
        return `Session complète : tu es ${answer?.position ?? 1}e sur la liste d'attente.`;
      return null;
    case "join_waitlist":
      if (status === "joined") return "Une place s'est libérée : tu es inscrit !";
      if (status === "waitlisted")
        return "Tu es sur la liste d'attente : une place libérée est pour toi.";
      return null;
    case "leave":
      return status === "left" ? "Tu n'es plus inscrit." : null;
    case "leave_waitlist":
      return status === "left" ? "Tu as quitté la liste d'attente." : null;
  }
}

/**
 * Traduit la réponse de la base en message. Seules les réussites connues sont confirmées :
 * un statut vide ou inconnu ne doit jamais s'afficher comme une réussite.
 */
export function signupFeedback(action: SignupAction, answer: Answer): SignupFeedback {
  const refusal = REFUSALS.get(answer?.status);
  if (refusal) return { tone: "error", message: refusal };

  const success = successMessage(action, answer);
  if (success) return { tone: "success", message: success };

  console.error("[signup] réponse inattendue", { action, answer });
  if (action === "join" || action === "join_waitlist") {
    return { tone: "error", message: "Inscription non confirmée. Réessaie dans un instant." };
  }
  // La désinscription a pu aboutir : on invite à vérifier au lieu d'annoncer un échec.
  return {
    tone: "info",
    message: "Vérifie sur la session que ta désinscription est bien prise en compte.",
  };
}
