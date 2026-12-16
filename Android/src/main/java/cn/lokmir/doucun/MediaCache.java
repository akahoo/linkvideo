package cn.lokmir.doucun;

import android.content.Context;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import androidx.core.content.FileProvider;
import java.io.*;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;
import org.json.*;

/** Only completed gallery items enter this private, non-backed-up directory. */
final class MediaCache {
    static final long DAY=86_400_000L;
    static final int[] CHOICES={30,15,7};
    static final ExecutorService maintenance=Executors.newSingleThreadExecutor();
    final Store db;
    final File root,outgoing;
    MediaCache(Store store){
        db=store;
        root=new File(db.context.getNoBackupFilesDir(),"recent-media");
        outgoing=new File(db.context.getCacheDir(),"outgoing");
    }
    int days(){
        int days=db.p.getInt("cacheDays",15);
        return days==7||days==30?days:15;
    }
    private static boolean managed(String name){
        return name.matches("[a-f0-9-]{36}\\.[a-zA-Z0-9]{1,10}");
    }
    // Called on the download thread while the final (possibly converted) file still exists.
    File keep(File source,String ext){
        if(!db.on("history")||!ext.matches("[a-zA-Z0-9]{1,10}"))return null;
        File file=new File(root,UUID.randomUUID()+"."+ext);
        try{
            if(!root.isDirectory()&&!root.mkdirs()||source.length()<=0||
                root.getUsableSpace()-source.length()<128L*1024*1024)throw new IOException();
            Files.copy(source.toPath(),file.toPath());
            if(file.length()!=source.length())throw new IOException();
            return file;
        }catch(Exception e){
            file.delete();
            db.p.edit().putBoolean("cacheMiss",true).apply();
            return null;
        }
    }
    File find(JSONObject item,long now){
        String name=item.optString("cache","");
        long saved=item.optLong("cachedAt");
        if(!managed(name)||saved<=0||now-saved>=days()*DAY)return null;
        File file=new File(root,name);
        return file.isFile()&&!Files.isSymbolicLink(file.toPath())&&file.length()>0&&
            file.length()==item.optLong("cacheBytes")?file:null;
    }
    static void attach(JSONObject item,File file,long now)throws JSONException{
        if(file!=null)item.put("cache",file.getName()).put("cachedAt",now).put("cacheBytes",file.length());
    }
    // Always check all members of a selection before opening another app.
    Uri forShare(Uri original,JSONObject item)throws IOException{
        try(ParcelFileDescriptor fd=db.context.getContentResolver().openFileDescriptor(original,"r")){
            if(fd!=null&&fd.getStatSize()!=0)return original;
        }catch(Exception unavailable){ /* Deleted, inaccessible or revoked. */ }
        File staged=stage(item);
        return FileProvider.getUriForFile(db.context,db.context.getPackageName()+".movies",staged);
    }
    File stage(JSONObject item)throws IOException{
        File source=find(item,System.currentTimeMillis());
        if(source==null)throw new FileNotFoundException();
        if(!outgoing.isDirectory()&&!outgoing.mkdirs()&&!outgoing.isDirectory())throw new IOException();
        String ext=source.getName().substring(source.getName().lastIndexOf('.'));
        File copy=new File(outgoing,UUID.randomUUID()+ext);
        try{
            try{Files.createLink(copy.toPath(),source.toPath());}
            catch(Exception unsupported){Files.copy(source.toPath(),copy.toPath());}
            if(copy.length()!=item.optLong("cacheBytes"))throw new IOException();
            // Links share mtime with the cache. Expiry uses the recorded save time instead.
            if(!copy.setLastModified(System.currentTimeMillis()))throw new IOException();
            return copy;
        }catch(Exception e){copy.delete();throw new IOException(e);}
    }
    // Keep the usual 20 groups plus every work with an unexpired local copy.
    // Run outside the UI thread. A publisher owns its new file until record() completes.
    long sweep(boolean clear,boolean forget,long now){
        synchronized(Store.class){
            Set<String> keep=new HashSet<>();
            JSONArray before=db.array("recent"),after=new JSONArray();
            for(int i=0;!forget&&i<before.length();i++){
                JSONObject group=before.optJSONObject(i);
                JSONArray items=group==null?null:group.optJSONArray("items");
                if(items==null)continue;
                boolean cached=false;
                for(int j=0;j<items.length();j++){
                    JSONObject item=items.optJSONObject(j);
                    if(item==null)continue;
                    File file=clear?null:find(item,now);
                    if(file!=null){cached=true;keep.add(file.getName());}
                    else {item.remove("cache");item.remove("cachedAt");item.remove("cacheBytes");}
                }
                if(cached||after.length()<20)after.put(group);
            }
            android.content.SharedPreferences.Editor edit=db.p.edit();
            if(forget)edit.remove("recent");
            else if(!after.toString().equals(db.p.getString("recent","[]")))edit.putString("recent",after.toString());
            if(clear)edit.remove("cacheMiss");
            edit.apply();
            long bytes=0;
            File[] files=root.listFiles();
            if(files!=null)for(File f:files){
                if(!managed(f.getName()))continue;
                if(!keep.contains(f.getName())&&(clear||!Transfer.busy||now-f.lastModified()>DAY))f.delete();
                bytes+=f.length();
            }
            File[] shares=outgoing.listFiles();
            if(shares!=null)for(File f:shares)if(managed(f.getName())&&now-f.lastModified()>DAY)f.delete();
            return bytes;
        }
    }
}
