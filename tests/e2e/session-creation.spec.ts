import { expect, test } from "@playwright/test";
import { cancelCreatedSession, createSessionViaUi, signIn, type CreatedSession } from "./helpers";

test.describe("Création de session", () => {
  let created: CreatedSession | null = null;

  test.afterEach(async ({ page }) => {
    if (created) await cancelCreatedSession(page, created);
    created = null;
  });

  test("un organisateur crée une session visible en détail et sur l'accueil", async ({ page }) => {
    await signIn(page);
    created = await createSessionViaUi(page, { maxPlayers: 12 });

    // Détail : titre, lieu, horaires et affluence à zéro inscrit.
    await expect(page.getByRole("heading", { level: 1, name: created.title })).toBeVisible();
    await expect(page.getByText("Gymnase E2E")).toBeVisible();
    await expect(page.getByText(/19\s*h\s*30/)).toBeVisible();
    await expect(page.getByTestId("affluence-count")).toHaveText("0 / 12 joueurs");

    // Accueil : la session apparaît dans la catégorie Intérieur.
    await page.goto("/");
    await expect(page.getByText(created.title)).toBeVisible();
  });

  test("le nombre de joueurs est limité de 2 à 50, avec un message clair", async ({ page }) => {
    await signIn(page);
    await page.goto("/session/nouvelle", { waitUntil: "networkidle" });
    await page.getByLabel("Lieu").fill("Gymnase E2E");
    // On referme l'autocomplétion IA pour ne pas masquer le bouton d'envoi.
    await page.getByRole("heading", { name: /Nouvelle session/i }).click();

    const input = page.getByLabel("Nombre maximal de joueurs");
    const message = () =>
      input.evaluate((el) => {
        const field = el as HTMLInputElement;
        return field.checkValidity() ? "" : field.validationMessage;
      });

    for (const [value, expected] of [
      ["2", ""],
      ["50", ""],
      ["1", "Au moins 2 joueurs."],
      ["51", "50 joueurs maximum."],
    ] as const) {
      await input.fill(value);
      await expect.poll(message, `${value} joueurs`).toBe(expected);
    }

    // 51 joueurs : l'envoi est bloqué, on reste sur le formulaire.
    await page.getByRole("button", { name: /Créer la session/i }).click();
    await expect(page).toHaveURL(/\/session\/nouvelle$/);

    // Choisir un terrain remet une valeur suggérée, donc valide.
    await page.getByRole("button", { name: "TOUT-TERRAIN" }).click();
    await expect.poll(message).toBe("");
  });
});
