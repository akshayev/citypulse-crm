"use client";

import { Spinner } from "@/components/ui/spinner";
import { useState } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { useForm } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { z } from "zod";
import { AuthCard } from "@/components/shell/brand";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { createClient } from "@/lib/supabase/client";
import { authErrorMessage } from "@/lib/supabase/auth-errors";

/**
 * Signup Form Schema (spec: 07-Forms-and-Validation.md)
 */
const signupSchema = z
  .object({
    fullName: z.string().min(2, "Name must be at least 2 characters"),
    email: z.string().email("Please enter a valid email address"),
    password: z.string().min(6, "Password must be at least 6 characters"),
    confirmPassword: z.string(),
  })
  .refine((data) => data.password === data.confirmPassword, {
    message: "Passwords don't match",
    path: ["confirmPassword"],
  });

type SignupFormData = z.infer<typeof signupSchema>;

export default function SignupPage() {
  const router = useRouter();
  const [serverError, setServerError] = useState<string | null>(null);
  const [isLoading, setIsLoading] = useState(false);

  const {
    register,
    handleSubmit,
    formState: { errors },
  } = useForm<SignupFormData>({
    resolver: zodResolver(signupSchema),
  });

  async function onSubmit(data: SignupFormData) {
    setIsLoading(true);
    setServerError(null);

    const supabase = createClient();
    let signupResult: Awaited<ReturnType<typeof supabase.auth.signUp>>;
    try {
      signupResult = await supabase.auth.signUp({
        email: data.email,
        password: data.password,
        options: {
          emailRedirectTo: `${window.location.origin}/login`,
          data: {
            // Only non-privileged profile data here. The role lives in
            // app_metadata (set server-side by a DB trigger), because
            // user_metadata is editable by the user and must NOT be trusted
            // for authorization.
            full_name: data.fullName,
          },
        },
      });
    } catch (e) {
      setServerError(authErrorMessage(e instanceof Error ? e : { message: "Failed to fetch" }));
      setIsLoading(false);
      return;
    }
    const { data: signupData, error } = signupResult;

    if (error) {
      setServerError(authErrorMessage(error));
      setIsLoading(false);
      return;
    }

    if (!signupData.session) {
      // Email confirmation required — send them to login where the conditional
      // confirm banner (and resend option) lives.
      router.push("/login?confirm=1");
      return;
    }

    router.push("/dashboard");
    router.refresh();
  }

  return (
    <AuthCard title="Create Account" subtitle="Join the CityPulse CRM platform">

        {/* Form */}
        <form onSubmit={handleSubmit(onSubmit)} className="space-y-5">
          {serverError && (
            <div className="p-3 rounded-lg bg-destructive/10 border border-destructive/20 text-destructive text-sm">
              {serverError}
            </div>
          )}

          {/* Full Name */}
          <div>
            <Label htmlFor="signup-name">
              Full Name
            </Label>
            <Input
              id="signup-name"
              type="text"
              autoComplete="name"
              
              placeholder="John Doe"
              {...register("fullName")}
            />
            {errors.fullName && (
              <p className="text-destructive text-xs mt-1.5">
                {errors.fullName.message}
              </p>
            )}
          </div>

          {/* Email */}
          <div>
            <Label htmlFor="signup-email">
              Email
            </Label>
            <Input
              id="signup-email"
              type="email"
              autoComplete="email"
              
              placeholder="you@company.com"
              {...register("email")}
            />
            {errors.email && (
              <p className="text-destructive text-xs mt-1.5">
                {errors.email.message}
              </p>
            )}
          </div>

          {/* Password */}
          <div>
            <Label htmlFor="signup-password">
              Password
            </Label>
            <Input
              id="signup-password"
              type="password"
              autoComplete="new-password"
              
              placeholder="••••••••"
              {...register("password")}
            />
            {errors.password && (
              <p className="text-destructive text-xs mt-1.5">
                {errors.password.message}
              </p>
            )}
          </div>

          {/* Confirm Password */}
          <div>
            <Label htmlFor="signup-confirm">
              Confirm Password
            </Label>
            <Input
              id="signup-confirm"
              type="password"
              autoComplete="new-password"
              
              placeholder="••••••••"
              {...register("confirmPassword")}
            />
            {errors.confirmPassword && (
              <p className="text-destructive text-xs mt-1.5">
                {errors.confirmPassword.message}
              </p>
            )}
          </div>

          {/* Submit */}
          <Button type="submit" disabled={isLoading} className="w-full">
            {isLoading && <Spinner className="text-primary-foreground" />}
            {isLoading ? "Creating account..." : "Create Account"}
          </Button>
        </form>

        {/* Footer */}
        <p className="text-center text-muted-foreground text-sm mt-6">
          Already have an account?{" "}
          <Link
            href="/login"
            className="font-medium text-primary hover:underline"
          >
            Sign in
          </Link>
        </p>
    </AuthCard>
  );
}
