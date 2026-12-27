import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import {
  joinSession,
  joinWaitlist,
  leaveSession,
  leaveWaitlist,
  type SignupResult,
} from "@/lib/basket";
import { signupFeedback, type SignupAction } from "@/lib/signup-feedback";

function report(action: SignupAction, result: SignupResult) {
  const { tone, message } = signupFeedback(action, result);
  toast[tone](message);
}

function reportUnknown(error: unknown) {
  const err = error as { code?: string; message?: string; details?: string } | null;
  console.error("[signup] échec inattendu", err);
  toast.error("Action impossible pour le moment. Réessaie dans un instant.");
}

export function useSignupToggle(userId: string | undefined) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: async ({ sessionId, joined }: { sessionId: string; joined: boolean }) => {
      if (!userId) throw new Error("Non connecté");
      return joined ? leaveSession(sessionId) : joinSession(sessionId);
    },
    onSuccess: (result, variables) => {
      queryClient.invalidateQueries({ queryKey: ["sessions"] });
      queryClient.invalidateQueries({ queryKey: ["session"] });
      report(variables.joined ? "leave" : "join", result);
    },
    onError: reportUnknown,
  });
}

/** Rejoindre / quitter la liste d'attente d'une session complète. */
export function useWaitlistToggle(userId: string | undefined) {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: async ({ sessionId, waiting }: { sessionId: string; waiting: boolean }) => {
      if (!userId) throw new Error("Non connecté");
      return waiting ? leaveWaitlist(sessionId) : joinWaitlist(sessionId);
    },
    onSuccess: (result, variables) => {
      queryClient.invalidateQueries({ queryKey: ["sessions"] });
      queryClient.invalidateQueries({ queryKey: ["session"] });
      report(variables.waiting ? "leave_waitlist" : "join_waitlist", result);
    },
    onError: reportUnknown,
  });
}
