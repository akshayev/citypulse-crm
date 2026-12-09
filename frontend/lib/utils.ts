import { clsx, type ClassValue } from "clsx";
import { twMerge } from "tailwind-merge";

/**
 * Merge Tailwind classes with clsx for conditional class composition.
 */
export function cn(...inputs: ClassValue[]) {
  return twMerge(clsx(inputs));
}

/**
 * Get the heat score color class based on score value.
 */
export function getHeatScoreClass(score: number): string {
  // Hot is orange (not red: red means error / Lost); warm amber; cold slate-blue.
  if (score >= 70)
    return "bg-orange-100 text-orange-800 dark:bg-orange-500/20 dark:text-orange-300";
  if (score >= 40)
    return "bg-amber-100 text-amber-800 dark:bg-amber-500/20 dark:text-amber-300";
  return "bg-slate-100 text-slate-700 dark:bg-slate-500/20 dark:text-slate-300";
}

/**
 * Format a phone number for display.
 */
export function formatPhone(phone: string | null): string {
  if (!phone) return "N/A";
  const digits = phone.replace(/\D/g, "");
  // India (target market): 10-digit mobile → "98765 43210"; with country code → "+91 98765 43210".
  if (digits.length === 10) {
    return `${digits.slice(0, 5)} ${digits.slice(5)}`;
  }
  if (digits.length === 12 && digits.startsWith("91")) {
    return `+91 ${digits.slice(2, 7)} ${digits.slice(7)}`;
  }
  return phone;
}

/**
 * Truncate text to a maximum length.
 */
export function truncate(text: string, maxLength: number): string {
  if (text.length <= maxLength) return text;
  return text.slice(0, maxLength) + "...";
}
