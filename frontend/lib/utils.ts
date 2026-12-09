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
  if (score >= 70) return "heat-hot";
  if (score >= 40) return "heat-warm";
  return "heat-cold";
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
