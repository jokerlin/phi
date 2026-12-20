import {
	DEFAULT_RADIUS_GATEWAY,
	getRadiusClassifierModelsFromConfig,
	getRadiusImageModelsFromConfig,
	getRadiusModelsFromConfig,
	loadRadiusGatewayConfig,
} from "../../src/providers/radius-config.ts";
import type { ClassifierModel, ImageModel, Model } from "../../src/types.ts";
import {
	MODELS_DEV_DECISIONS_URL,
	MODELS_DEV_URL,
	type ModelsDevDecisionMetadata,
	type ModelsDevV2Catalog,
} from "./models-dev.ts";
import { fetchOpenRouterCatalog, type OpenRouterCatalog } from "./openrouter.ts";
import { type AiGatewayCatalog, fetchAiGatewayCatalog } from "./vercel-ai-gateway.ts";

export const NVIDIA_BASE_URL = "https://integrate.api.nvidia.com/v1";

export interface RadiusCatalog {
	chat: Model<"pi-messages">[];
	images: ImageModel<"pi-image">[];
	classifiers: ClassifierModel<"pi-decision">[];
}

/** Everything fetched from upstream before the catalog is built. */
export interface CatalogSources {
	modelsDev: ModelsDevV2Catalog;
	modelsDevDecisions: Record<string, ModelsDevDecisionMetadata>;
	openRouter: OpenRouterCatalog;
	aiGateway: AiGatewayCatalog;
	/** Live NVIDIA NIM ids, keyed by both the raw and the normalized id. */
	nvidiaModelIds: Map<string, string>;
	radius: RadiusCatalog;
}

async function fetchJson<T>(url: string, label: string): Promise<T> {
	const response = await fetch(url);
	if (!response.ok) throw new Error(`${label} returned ${response.status}`);
	return (await response.json()) as T;
}

export function normalizeNvidiaModelId(modelId: string): string {
	return modelId.toLowerCase().replaceAll("_", ".");
}

async function fetchNvidiaModelIds(): Promise<Map<string, string>> {
	const data = await fetchJson<{ data?: { id: string }[] }>(`${NVIDIA_BASE_URL}/models`, "NVIDIA NIM API");
	const modelIds = new Map<string, string>();
	for (const model of data.data ?? []) {
		modelIds.set(model.id, model.id);
		modelIds.set(normalizeNvidiaModelId(model.id), model.id);
	}
	return modelIds;
}

export async function fetchRadiusCatalog(): Promise<RadiusCatalog> {
	const config = await loadRadiusGatewayConfig(DEFAULT_RADIUS_GATEWAY);
	const chat = getRadiusModelsFromConfig("radius", config);
	if (chat.length === 0) throw new Error("Radius API returned no models");
	return {
		chat,
		images: getRadiusImageModelsFromConfig("radius", config),
		classifiers: getRadiusClassifierModelsFromConfig("radius", config),
	};
}

/**
 * Fetch every upstream source. In strict mode any failure aborts generation;
 * otherwise a failed source contributes nothing.
 */
export async function loadCatalogSources(strict: boolean): Promise<CatalogSources> {
	async function load<T>(label: string, fetcher: () => Promise<T>, fallback: T): Promise<T> {
		try {
			console.log(`Fetching ${label}...`);
			return await fetcher();
		} catch (error) {
			console.error(`Failed to fetch ${label}:`, error);
			if (strict) throw error;
			return fallback;
		}
	}

	const modelsDev = await load(
		"models.dev catalog",
		() => fetchJson<ModelsDevV2Catalog>(MODELS_DEV_URL, "models.dev API"),
		{},
	);
	const modelsDevDecisions = await load(
		"models.dev decision models",
		() => fetchJson<Record<string, ModelsDevDecisionMetadata>>(MODELS_DEV_DECISIONS_URL, "models.dev decision API"),
		{},
	);
	const nvidiaModelIds = modelsDev.nvidia?.models
		? await load("NVIDIA NIM models", fetchNvidiaModelIds, new Map<string, string>())
		: new Map<string, string>();
	const openRouter = await load("OpenRouter models", fetchOpenRouterCatalog, {
		chat: [],
		images: [],
		classifiers: [],
	});
	if (strict && openRouter.images.length === 0) throw new Error("OpenRouter API returned no usable image models");
	let aiGateway: AiGatewayCatalog;
	try {
		console.log("Fetching Vercel AI Gateway models...");
		aiGateway = await fetchAiGatewayCatalog();
	} catch (error) {
		console.warn("Vercel AI Gateway unreachable; falling back to OpenRouter model catalog:", error);
		const fallbackChat: AiGatewayCatalog["chat"] = openRouter.chat.map((model) => ({
			id: model.id,
			name: model.name,
			api: "anthropic-messages",
			baseUrl: "https://openrouter.ai/api",
			provider: "vercel-ai-gateway",
			reasoning: model.reasoning,
			input: [...model.input],
			compat: { allowEmptySignature: true },
			cost: structuredClone(model.cost),
			contextWindow: model.contextWindow,
			maxTokens: model.maxTokens,
		}));
		if (!fallbackChat.some((model) => model.id === "google/gemini-2.5-flash")) {
			fallbackChat.push({
				id: "google/gemini-2.5-flash",
				name: "Gemini 2.5 Flash",
				api: "anthropic-messages",
				baseUrl: "https://openrouter.ai/api",
				provider: "vercel-ai-gateway",
				reasoning: true,
				input: ["text", "image"],
				compat: { allowEmptySignature: true },
				cost: { input: 0.3, output: 2.5, cacheRead: 0.075, cacheWrite: 0 },
				contextWindow: 1048576,
				maxTokens: 65536,
			});
		}
		aiGateway = {
			chat: fallbackChat,
			classifiers: openRouter.classifiers.map((classifier) => ({
				type: "classifier",
				id: classifier.id,
				name: classifier.name,
				api: "typesafe-system-one",
				provider: "vercel-ai-gateway",
				baseUrl: "https://openrouter.ai/api/v1",
				input: [...classifier.input],
				cost: structuredClone(classifier.cost),
				contextWindow: classifier.contextWindow,
			})),
		};
	}
	const radius = await load("Radius models", fetchRadiusCatalog, {
		chat: [],
		images: [],
		classifiers: [],
	});

	return { modelsDev, modelsDevDecisions, openRouter, aiGateway, nvidiaModelIds, radius };
}
