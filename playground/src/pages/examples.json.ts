import { all } from "../lib/programs.ts";

export const GET = () => Response.json(all);
