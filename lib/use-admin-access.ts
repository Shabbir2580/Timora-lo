"use client"
import {useEffect,useState} from "react"
import {createClient} from "@/lib/supabase/client"
export function useAdminAccess(){
 const [authorized,setAuthorized]=useState(false)
 const [checking,setChecking]=useState(true)
 useEffect(()=>{let active=true;async function verify(){try{const db=createClient();const {data:{user},error:authError}=await db.auth.getUser();if(authError||!user)return;const {data,error}=await db.from("staff_roles").select("role").eq("user_id",user.id).maybeSingle();if(active&&!error&&data?.role==="admin")setAuthorized(true)}catch{}finally{if(active)setChecking(false)}}void verify();return()=>{active=false}},[])
 return {authorized,checking}
}
