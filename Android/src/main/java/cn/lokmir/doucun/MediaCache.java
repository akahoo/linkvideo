package cn.lokmir.doucun;

import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.database.Cursor;
import android.provider.MediaStore;
import android.webkit.MimeTypeMap;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import androidx.core.content.FileProvider;
import java.io.*;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;
import org.json.*;

/** Only completed downloads enter this private, non-backed-up directory. */
class MediaCache {
    static final long DAY=86_400_000L;
    static final int[] CHOICES={30,15,7};
    static final int[] LIMITS={1,5,10};
    static final long GB=1_000_000_000L;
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
    int limitGB(){
        int value=db.p.getInt("cacheGB",1);
        return value==5||value==10?value:1;
    }
    // Some providers omit common entries in one direction of the MIME map.
    static String extension(String mime){
        mime=mime.split(";",2)[0].trim().toLowerCase(Locale.ROOT);
        return switch(mime){
            case "video/mp4","video/x-mp4" -> "mp4";
            case "video/quicktime" -> "mov";
            case "image/jpeg" -> "jpg";
            case "image/webp" -> "webp";
            case "image/png" -> "png";
            case "image/gif" -> "gif";
            default -> MimeTypeMap.getSingleton().getExtensionFromMimeType(mime);
        };
    }
    static String mime(String ext){
        ext=ext.toLowerCase(Locale.ROOT);
        return switch(ext){
            case "mp4" -> "video/mp4";
            case "mov" -> "video/quicktime";
            case "jpg","jpeg" -> "image/jpeg";
            case "webp" -> "image/webp";
            case "png" -> "image/png";
            case "gif" -> "image/gif";
            default -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext);
        };
    }
    String shareMime(Uri uri){
        String name=uri.getLastPathSegment();
        if((db.context.getPackageName()+".movies").equals(uri.getAuthority())&&name!=null&&name.contains(".")){
            String type=mime(name.substring(name.lastIndexOf('.')+1));
            if(type!=null)return type;
        }
        return db.context.getContentResolver().getType(uri);
    }
    private static boolean managed(String name){
        return name.matches("[a-f0-9-]{36}\\.[a-zA-Z0-9]{1,10}");
    }
    // Called on the download thread while the final (possibly converted) file still exists.
    File keep(File source,String ext){return keep(source,ext,false);}
    File keep(File source,String ext,boolean ownedTemporary){
        if(!ext.matches("[a-zA-Z0-9]{1,10}"))return null;
        File file=new File(root,UUID.randomUUID()+"."+ext);
        try{
            if(!root.isDirectory()&&!root.mkdirs()||source.length()<=0||source.length()>limitGB()*GB||
                root.getUsableSpace()-source.length()<128L*1024*1024)throw new IOException();
            if(ownedTemporary){
                // The caller owns this closed, immutable temporary and unlinks it after commit.
                try{Files.createLink(file.toPath(),source.toPath());}
                catch(IOException|UnsupportedOperationException unavailable){Files.copy(source.toPath(),file.toPath());}
            }else Files.copy(source.toPath(),file.toPath());
            if(file.length()!=source.length())throw new IOException();
            return file;
        }catch(Exception e){
            file.delete();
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
        try{
            File staged=stage(item);
            return FileProvider.getUriForFile(db.context,db.context.getPackageName()+".movies",staged);
        }catch(Exception unavailable){ /* Expired or not enough space to stage. */ }
        if("doucun".equals(original.getScheme()))throw new FileNotFoundException();
        try(ParcelFileDescriptor fd=db.context.getContentResolver().openFileDescriptor(original,"r")){
            if(fd!=null&&fd.getStatSize()!=0)return original;
        }catch(Exception unavailable){ /* Deleted, inaccessible or revoked. */ }
        throw new FileNotFoundException();
    }
    static byte[] digest(InputStream input)throws IOException{
        if(input==null)throw new IOException("无法读取相册文件");
        try(InputStream stream=input){
            java.security.MessageDigest hash=java.security.MessageDigest.getInstance("SHA-256");
            byte[] buffer=new byte[65536];int n;
            while((n=stream.read(buffer))!=-1)hash.update(buffer,0,n);
            return hash.digest();
        }catch(java.security.NoSuchAlgorithmException impossible){throw new IOException(impossible);}
    }
    // Query the current, visible library on each export. Equal file sizes alone
    // are insufficient, so compare content before skipping a file.
    private boolean alreadySaved(File source,boolean video,List<File> batch)throws IOException{
        ContentResolver cr=db.context.getContentResolver();
        Uri collection=video?MediaStore.Video.Media.EXTERNAL_CONTENT_URI:MediaStore.Images.Media.EXTERNAL_CONTENT_URI;
        byte[] hash=null;
        for(File other:batch)if(other.length()==source.length()){
            if(hash==null)hash=digest(new FileInputStream(source));
            if(Arrays.equals(hash,digest(new FileInputStream(other))))return true;
        }
        String filter=MediaStore.MediaColumns.SIZE+"=? AND "+MediaStore.MediaColumns.IS_PENDING+"=0";
        try(Cursor rows=cr.query(collection,new String[]{MediaStore.MediaColumns._ID},filter,
            new String[]{String.valueOf(source.length())},null)){
            if(rows==null)throw new IOException("相册暂不可用");
            while(rows.moveToNext()){
                Uri uri=ContentUris.withAppendedId(collection,rows.getLong(0));
                if(hash==null)hash=digest(new FileInputStream(source));
                try{
                    if(Arrays.equals(hash,digest(cr.openInputStream(uri))))return true;
                }catch(FileNotFoundException removed){ /* deleted since query */ }
            }
        }
        return false;
    }
    // Serialize manual and automatic checks with their writes across cache instances.
    private static final Object albumLock=new Object();
    int saveToAlbum(List<JSONObject> selection)throws IOException{
        synchronized(albumLock){return writeMissing(selection);}
    }
    private int writeMissing(List<JSONObject> selection)throws IOException{
        ContentResolver cr=db.context.getContentResolver();
        ArrayList<File> sources=new ArrayList<>();
        ArrayList<JSONObject> missing=new ArrayList<>();
        for(int i=0;i<selection.size();i++){
            JSONObject item=selection.get(i);
            File source=find(item,System.currentTimeMillis());
            if(source==null)throw new FileNotFoundException("第 "+(i+1)+" 项没有可用缓存，请重新下载");
            if(alreadySaved(source,item.optBoolean("video"),sources))continue;
            missing.add(item);
            sources.add(source);
        }
        if(missing.isEmpty())return 0;
        ArrayList<Uri> created=new ArrayList<>();
        try{
            for(int i=0;i<sources.size();i++){
                File file=sources.get(i);
                boolean video=missing.get(i).optBoolean("video");
                String ext=file.getName().substring(file.getName().lastIndexOf('.')+1);
                String mime=mime(ext);
                if(mime==null||!mime.startsWith(video?"video/":"image/"))throw new IOException();
                ContentValues v=new ContentValues();
                v.put(MediaStore.MediaColumns.DISPLAY_NAME,"DouCun_"+System.currentTimeMillis()+"_"+(i+1)+"."+ext);
                v.put(MediaStore.MediaColumns.MIME_TYPE,mime);
                v.put(MediaStore.MediaColumns.RELATIVE_PATH,DownloadRemoval.destination(video,true));
                v.put(MediaStore.MediaColumns.IS_PENDING,1);
                Uri collection=video?MediaStore.Video.Media.EXTERNAL_CONTENT_URI:MediaStore.Images.Media.EXTERNAL_CONTENT_URI;
                Uri target=null;
                try{target=cr.insert(collection,v);}catch(IllegalArgumentException | SecurityException unsupported){}
                if(target==null){
                    v.put(MediaStore.MediaColumns.RELATIVE_PATH,DownloadRemoval.destination(video,false));
                    v.put(MediaStore.MediaColumns.DISPLAY_NAME,"DouCunSaved_"+System.currentTimeMillis()+"_"+(i+1)+"."+ext);
                    target=cr.insert(collection,v);
                }
                if(target==null)throw new IOException();
                created.add(target);
                try(OutputStream out=cr.openOutputStream(target)){
                    if(out==null||Files.copy(file.toPath(),out)!=missing.get(i).optLong("cacheBytes"))throw new IOException();
                }
            }
            ContentValues done=new ContentValues();
            done.put(MediaStore.MediaColumns.IS_PENDING,0);
            for(Uri target:created)if(cr.update(target,done,null,null)!=1)throw new IOException();
            rememberPhotoExports(missing,created);
            return created.size();
        }catch(Exception e){
            for(Uri target:created)try{cr.delete(target,null,null);}catch(Exception ignored){}
            throw new IOException(e);
        }
    }
    static final String PHOTO_SYNC="syncAlbumPhotoDeletion";
    static final String SYNC_EPOCH="photoSyncEpoch";

    // Only receipts for our own completed writes can cause local removal.
    // A content match in somebody else's album never grants that authority.
    String libraryVersion(){
        if(!android.os.Environment.MEDIA_MOUNTED.equals(android.os.Environment.getExternalStorageState()))return "";
        try{
            String version=MediaStore.getVersion(db.context);
            return version==null?"":version;
        }catch(RuntimeException unavailable){return "";}
    }
    void rememberPhotoExports(List<JSONObject> items,List<Uri> targets){
        String epoch=db.p.getString(SYNC_EPOCH,"initial");
        if(epoch.isEmpty()||!db.on(PHOTO_SYNC))return;
        String version=libraryVersion();
        if(version.isEmpty())return;
        Map<String,String> receipts=new HashMap<>();
        for(int i=0;i<items.size();i++){
            JSONObject item=items.get(i);
            if(!item.optBoolean("video")&&managed(item.optString("cache")))
                receipts.put(item.optString("cache"),targets.get(i).toString());
        }
        if(receipts.isEmpty())return;
        synchronized(Store.class){
            try{
                JSONArray recent=db.array("recent");
                for(int g=0;g<recent.length();g++){
                    JSONArray rows=recent.getJSONObject(g).getJSONArray("items");
                    for(int j=0;j<rows.length();j++){
                        JSONObject row=rows.getJSONObject(j);
                        String uri=receipts.get(row.optString("cache"));
                        if(uri!=null)row.put("photoTarget",uri).put("photoEpoch",epoch).put("photoVersion",version);
                    }
                }
                db.p.edit().putString("recent",recent.toString()).apply();
            }catch(JSONException invalid){/* Leave the export intact without a receipt. */}
        }
    }

    boolean deletedPhoto(Uri target){
        try{
            if(!"media".equals(target.getAuthority())||!"content".equals(target.getScheme()))return false;
            long id=ContentUris.parseId(target);
            if(!target.equals(ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI,id))&&
               !target.equals(ContentUris.withAppendedId(MediaStore.Images.Media.getContentUri("external_primary"),id)))return false;
            boolean trash=android.os.Build.VERSION.SDK_INT>=30;
            android.os.Bundle args=new android.os.Bundle();
            if(trash)args.putInt(MediaStore.QUERY_ARG_MATCH_TRASHED,MediaStore.MATCH_INCLUDE);
            String[] fields=trash?new String[]{"_id","is_trashed"}:new String[]{"_id"};
            try(Cursor c=db.context.getContentResolver().query(target,fields,args,null)){
                if(c==null||c.getExtras().getBoolean(android.provider.DocumentsContract.EXTRA_LOADING,false)||c.getExtras().containsKey(android.provider.DocumentsContract.EXTRA_ERROR))return false;
                if(!c.moveToFirst())return c.getCount()==0;
                return trash&&c.getLong(0)==id&&c.getInt(1)==1;
            }
        }catch(RuntimeException unavailable){return false;}
    }

    boolean syncDeletedPhotos(){
        synchronized(albumLock){
            String epoch=db.p.getString(SYNC_EPOCH,"initial");
            if(epoch.isEmpty()||!db.on(PHOTO_SYNC))return false;
            String version=libraryVersion();
            if(version.isEmpty())return false;
            String snapshot=db.p.getString("recent","[]");
            Set<String> removed=new HashSet<>(),keep=new HashSet<>();
            JSONArray recent;
            try{
                recent=new JSONArray(snapshot);
                for(int g=recent.length()-1;g>=0;g--){
                    JSONArray rows=recent.getJSONObject(g).getJSONArray("items");
                    for(int i=rows.length()-1;i>=0;i--){
                        JSONObject item=rows.getJSONObject(i);
                        String name=item.optString("cache");
                        if(!item.optBoolean("video")&&managed(name)&&epoch.equals(item.optString("photoEpoch"))
                                &&version.equals(item.optString("photoVersion"))&&deletedPhoto(Uri.parse(item.optString("photoTarget")))){
                            removed.add(name);
                            rows.remove(i);
                        }else keep.add(name);
                    }
                    if(rows.length()==0)recent.remove(g);
                }
            }catch(JSONException invalid){return false;}
            if(removed.isEmpty()||!version.equals(libraryVersion()))return false;
            synchronized(Store.class){
                if(!snapshot.equals(db.p.getString("recent","[]"))||!db.on(PHOTO_SYNC)
                        ||!epoch.equals(db.p.getString(SYNC_EPOCH,"initial")))return false;
                if(!db.p.edit().putString("recent",recent.toString()).commit())return false;
                removed.removeAll(keep);
                for(String name:removed)new File(root,name).delete();
                return true;
            }
        }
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
    static void detach(JSONObject item){
        item.remove("cache");item.remove("cachedAt");item.remove("cacheBytes");
    }
    // Run outside the UI thread. A publisher owns its new file until record() completes.
    long sweep(boolean clear,boolean forget,long now){
        return sweep(clear,forget,now,limitGB()*GB);
    }
    long sweep(boolean clear,boolean forget,long now,long maxBytes){
        synchronized(Store.class){
            Set<String> keep=new HashSet<>(),tracked=new HashSet<>();
            ArrayList<JSONObject> copies=new ArrayList<>();
            long total=0;
            JSONArray before=db.array("recent");
            for(int i=before.length()-1;!forget&&i>=0;i--){
                JSONObject group=before.optJSONObject(i);
                JSONArray items=group==null?null:group.optJSONArray("items");
                if(items==null)continue;
                for(int j=0;j<items.length();j++){
                    JSONObject item=items.optJSONObject(j);
                    if(item==null||!item.has("cache"))continue;
                    tracked.add(item.optString("cache"));
                    File file=clear?null:find(item,now);
                    if(file==null){detach(item);continue;}
                    copies.add(item);
                    total+=file.length();
                    keep.add(file.getName());
                }
            }
            if(total>maxBytes){
                copies.sort(Comparator.comparingLong(o->o.optLong("cachedAt")));
                for(JSONObject item:copies){
                    if(total<=maxBytes)break;
                    total-=item.optLong("cacheBytes");
                    keep.remove(item.optString("cache"));
                    detach(item);
                }
            }
            android.content.SharedPreferences.Editor edit=db.p.edit();
            if(forget)edit.remove("recent");
            else if(keep.size()<tracked.size())edit.putString("recent",before.toString());
            edit.apply();
            long bytes=0;
            File[] files=root.listFiles();
            if(files!=null)for(File f:files){
                if(!managed(f.getName()))continue;
                if(!keep.contains(f.getName())&&(clear||tracked.contains(f.getName())||!Transfer.busy||now-f.lastModified()>DAY))f.delete();
                bytes+=f.length();
            }
            File[] shares=outgoing.listFiles();
            if(shares!=null)for(File f:shares)if(managed(f.getName())&&now-f.lastModified()>DAY)f.delete();
            return bytes;
        }
    }
}
